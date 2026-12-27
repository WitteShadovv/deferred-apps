"""Tests for service.py, on a private D-Bus session with a stand-in for Nix.

    DEFERRED_APPS_SEARCH_JEEPNEY=/path/to/site-packages \\
        python3 -m unittest discover -s search/tests -p test_service.py

Without jeepney or dbus-daemon the tests are skipped. With DEFERRED_APPS_SEARCH_GNOME_XML and
DEFERRED_APPS_SEARCH_KRUNNER_XML, the interfaces are compared with the files of these projects.
"""

import contextlib
import json
import os
import shutil
import signal
import subprocess
import sys
import time
import unittest
from pathlib import Path
from unittest import mock
from xml.etree import ElementTree

HERE = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(HERE), str(HERE / "tests")]
JEEPNEY = os.environ.get("DEFERRED_APPS_SEARCH_JEEPNEY", "")
if JEEPNEY:
    sys.path.append(JEEPNEY)

import test_open
import test_run

import search

try:
    import jeepney
    import service
    from jeepney.io.blocking import open_dbus_connection
except ImportError as error:
    raise unittest.SkipTest(f"no jeepney: {error}") from None

BUS = """\
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:dir={base}</listen>
  <servicedir>{base}/services</servicedir>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
"""

HOSTILE_IDS = [
    "",
    "hello",  # in nixpkgs, but not in the index
    "gimp\n",
    "gimp;reboot",
    "../gimp",
    "--yes",
    "/nix/store/x",
    "github:evil/flake#gimp",
    "ѕpotify",  # the first letter is Cyrillic
    "g" * 500_000,
]
HOSTILE_TERMS = [
    [],
    [""],
    [" ", "\t", "\n"],
    ["a"],
    ["--limit", "0"],
    ["$(reboot)", "`reboot`", "%s%n", "\\0"],
    ["\u202egpj.exe", "\u200b", "\x01\x1b[2J"],
    ["<b>", "&amp;", "'\""],
    ["🎬" * 1000],
    ["ﷺ" * 1000],
    ["é" * 300_000],
    ["x" * 900_000],
    ["video"] * 50_000,
    [""] * 100_000,
]


class ServiceTest(unittest.TestCase):
    """The methods, without a bus."""

    def setUp(self):
        self.started = []
        self.service = service.Service()

        def popen(command, **options):
            self.started.append((command, options))
            return mock.Mock()

        no_process = mock.patch.object(service.subprocess, "Popen", popen)
        # The computer that runs the tests may have flatnix
        no_flatnix = mock.patch.object(service.sandbox, "is_blocked", lambda: False)
        environment = mock.patch.dict(
            os.environ,
            {"XDG_STATE_HOME": "/nowhere", "DBUS_STARTER_ADDRESS": "unix:x"},
        )
        for patch in (no_process, no_flatnix, environment):
            patch.start()
            self.addCleanup(patch.stop)

    def test_results(self):
        found = self.service.GetInitialResultSet(["video", "editor"])
        self.assertIn("kdePackages.kdenlive", found[:5])
        self.assertLessEqual(len(found), service.GNOME_RESULTS)
        self.assertEqual(
            self.service.GetSubsearchResultSet(["gimp"], ["video", "editor"]), found
        )
        matches = self.service.Match("video editor")
        self.assertEqual([m[0] for m in matches], found[: service.KRUNNER_RESULTS])
        for match in matches:
            self.assertEqual(match[3], 0)
            self.assertTrue(0 < match[4] <= 1)

    def test_metas_are_in_the_order_of_the_ids(self):
        # GNOME drops all results if one is missing
        found = self.service.GetInitialResultSet(["video", "editor"])[::-1]
        metas = self.service.GetResultMetas(found)
        self.assertEqual([meta["id"][1] for meta in metas], found)

    def test_descriptions(self):
        def text(attribute):
            return self.service.GetResultMetas([attribute])[0]["description"][1]

        self.assertRegex(text("kdePackages.kdenlive"), r"^Up to .* · Video Editor$")
        self.assertTrue(text("spotify").startswith("Proprietary · "))
        self.assertTrue(text("steam").startswith("Needs a system setting · "))
        with mock.patch.object(search, "ready_attributes", lambda: {"gimp"}):
            self.assertTrue(text("gimp").startswith("Ready · "))
        with mock.patch.object(service.sandbox, "is_used", lambda: True):
            self.assertTrue(text("kitty").startswith("Limited in the sandbox · "))
            self.assertTrue(text("kdePackages.kdenlive").startswith("Up to "))
        with mock.patch.object(service.sandbox, "is_blocked", lambda: True):
            self.assertTrue(text("gimp").startswith("Cannot start with flatnix · "))
            subtext = self.service.Match("gimp")[0][5]["subtext"][1]
            self.assertTrue(subtext.startswith("Cannot start with flatnix · "))

    def test_token_is_used_once(self):
        self.service.SetActivationToken("token-1")
        self.service.Teardown()
        self.service.Run("gimp", "")
        self.service.Run("gimp", "")
        first, second = (options["env"] for _, options in self.started)
        self.assertEqual(first["XDG_ACTIVATION_TOKEN"], "token-1")
        self.assertNotIn("XDG_ACTIVATION_TOKEN", second)
        self.assertNotIn("DBUS_STARTER_ADDRESS", first)

    def test_odd_tokens_are_dropped(self):
        for token in ("", "a b", "a\n", "ä", "x" * 100_000):
            self.service.SetActivationToken(token)
            self.assertIsNone(self.service.token)

    def test_commands(self):
        self.service.ActivateResult("gimp", ["g"], 0)
        self.service.Run("gimp", "")
        self.service.LaunchSearch(["--yes", "x" * 1000], 0)
        commands = [command[3:] for command, _ in self.started]
        self.assertEqual(commands[:2], [["open", "gimp"]] * 2)
        self.assertEqual(commands[2][:3], ["open", "--search", "--"])
        self.assertEqual(len(commands[2][3]), search.MAX_QUERY)

    def test_only_apps_of_the_index(self):
        for attribute in HOSTILE_IDS:
            with self.subTest(attribute[:30]):
                self.assertEqual(self.service.GetResultMetas([attribute]), [])
                with self.assertRaises(service.CallError):
                    self.service.ActivateResult(attribute, [], 0)
                with self.assertRaises(service.CallError):
                    self.service.Run(attribute, "")
        with self.assertRaises(service.CallError):
            self.service.Run("gimp", "action")
        self.assertEqual(self.started, [])

    def test_searching_starts_nothing_and_opens_no_connection(self):
        events, active = [], True

        def hook(event, _arguments):
            if active and event.startswith(
                ("socket.", "subprocess.", "os.exec", "os.fork", "os.posix_spawn")
            ):
                events.append(event)

        sys.addaudithook(hook)  # there is no way to remove it
        try:
            self.service.GetInitialResultSet(["video", "editor"])
            self.service.GetSubsearchResultSet([], ["browser"])
            self.service.GetResultMetas(["gimp", "spotify"])
            self.service.Match("music")
            self.service.Introspect()
        finally:
            active = False
        self.assertEqual(events, [])


class InterfaceTest(unittest.TestCase):
    @staticmethod
    def methods(xml):
        """Interface -> method -> signature of the arguments and of the answer."""
        found = {}
        for interface in ElementTree.fromstring(xml).iter("interface"):
            methods = found[interface.get("name")] = {}
            for method in interface.iter("method"):
                methods[method.get("name")] = tuple(
                    "".join(
                        argument.get("type")
                        for argument in method.iter("arg")
                        if argument.get("direction", "in") == direction
                    )
                    for direction in ("in", "out")
                )
        return found

    def test_introspection(self):
        self.assertEqual(self.methods(service.introspection()), service.INTERFACES)

    def test_every_method_exists(self):
        for methods in service.INTERFACES.values():
            for method in methods:
                self.assertTrue(callable(getattr(service.Service, method)))

    def test_same_as_in_gnome_shell_and_krunner(self):
        for variable, name in (
            ("DEFERRED_APPS_SEARCH_GNOME_XML", service.GNOME),
            ("DEFERRED_APPS_SEARCH_KRUNNER_XML", service.KRUNNER),
        ):
            with self.subTest(name):
                if not (file := os.environ.get(variable)):
                    self.skipTest(f"{variable} is not set")
                theirs = self.methods(Path(file).read_text())
                self.assertEqual(theirs[name], service.INTERFACES[name])


@unittest.skipUnless(shutil.which("dbus-daemon"), "no dbus-daemon")
class BusTest(test_run.Case):
    """The whole way from a call on the bus to a window or an app."""

    IDLE = 20

    def setUp(self):
        super().setUp()
        program = Path(self.path("program"))
        program.mkdir()
        for name in (
            "main",
            "open",
            "entries",
            "run",
            "sandbox",
            "search",
            "service",
            "window",
        ):
            text = (HERE / f"{name}.py").read_text()
            for old, new in (
                ('STORE_DIR = "/nix/store"', f"STORE_DIR = {self.store!r}"),
                ('"/etc/flatnix"', repr(self.path("flatnix"))),
                ('JEEPNEY = ""', f"JEEPNEY = {JEEPNEY!r}"),
            ):
                text = text.replace(old, new)
            if name == "open":
                text += "import robot\nrobot.install(sys.modules[__name__], os.environ['FAKE'])\n"
            (program / f"{name}.py").write_text(text)
        shutil.copy(HERE / "tests/robot.py", program)
        shutil.copy(HERE / "index.json", program)
        self.start_bus()

    def start_bus(self):
        os.mkdir(self.path("services"))
        self.write(
            f"services/{service.NAME}.service",
            f"[D-BUS Service]\nName={service.NAME}\n"
            f"Exec={sys.executable} -I {self.path('program/main.py')}"
            f" service --idle {self.IDLE}\n",
        )
        self.write("bus.conf", BUS.format(base=self.base))
        self.write_json("scenario.json", self.scenario)
        self.environment |= {
            "FAKE": self.base,
            "XDG_RUNTIME_DIR": self.base,
            "DISPLAY": os.environ.get("DISPLAY", ""),
        }
        self.addCleanup(self.stop_rest)
        log = open(self.path("bus.log"), "w")  # noqa: SIM115 - closed below
        self.addCleanup(log.close)
        self.daemon = subprocess.Popen(
            ["dbus-daemon", f"--config-file={self.path('bus.conf')}"]
            + ["--nofork", "--print-address"],
            stdout=subprocess.PIPE,
            stderr=log,
            env=self.environment,
            text=True,
        )
        self.addCleanup(self.daemon.stdout.close)
        self.addCleanup(self.daemon.wait)
        self.addCleanup(self.daemon.terminate)
        address = self.daemon.stdout.readline().strip()
        self.connection = open_dbus_connection(address)
        self.addCleanup(self.connection.close)

    def processes(self, text):
        """The processes of this test with this text in the command line."""
        found = []
        for directory in Path("/proc").glob("[0-9]*"):
            with contextlib.suppress(OSError):
                line = (directory / "cmdline").read_bytes().decode(errors="replace")
                line = line.replace("\0", " ")
                if self.base in line and text in line:
                    found.append(int(directory.name))
        return found

    def stop_rest(self):
        """Commands and apps go on without the service, but not without the test."""

        def stopped():
            found = self.processes("")
            for pid in found:
                with contextlib.suppress(ProcessLookupError):
                    os.kill(pid, signal.SIGKILL)
            return not found

        self.wait_until(stopped)

    def ask(self, interface, member, signature=None, body=(), path=service.PATH):
        address = jeepney.DBusAddress(path, service.NAME, interface)
        call = jeepney.new_method_call(address, member, signature, body)
        reply = self.connection.send_and_get_reply(call, timeout=test_run.WAIT)
        if reply.header.message_type is jeepney.MessageType.error:
            return reply.header.fields[jeepney.HeaderFields.error_name]
        return reply.body[0] if reply.body else None

    def gnome(self, member, *arguments):
        signature = service.INTERFACES[service.GNOME][member][0]
        return self.ask(service.GNOME, member, signature or None, arguments)

    def krunner(self, member, *arguments):
        signature = service.INTERFACES[service.KRUNNER][member][0]
        return self.ask(service.KRUNNER, member, signature or None, arguments)

    def bus(self, message):
        reply = self.connection.send_and_get_reply(message, timeout=test_run.WAIT)
        if reply.header.message_type is jeepney.MessageType.error:
            return None
        return reply.body[0]

    def pid(self):
        """The process of the service, or None."""
        return self.bus(jeepney.message_bus.GetConnectionUnixProcessID(service.NAME))

    def wait_until(self, condition):
        deadline = time.monotonic() + test_run.WAIT
        while not (value := condition()):
            self.assertLess(time.monotonic(), deadline, "this took too long")
            time.sleep(0.05)
        return value

    def windows(self):
        """What the windows have shown. test_open.py explains the log."""
        states = [
            json.loads(line)["state"] for line in self.read("windows").splitlines()
        ]
        before = [None, *states]
        return [now for now, last in zip(states, before, strict=False) if now != last]

    def steps(self):
        return [json.loads(line)[0] for line in self.read("calls").splitlines()]

    # Starting apps

    def answers(self, **answers):
        self.write_json("answers", answers)

    @test_open.needs_window
    def test_new_app_is_not_downloaded_without_consent(self):
        # The first call starts the service
        self.assertIn(
            "kdePackages.kdenlive",
            self.gnome("GetInitialResultSet", ["video", "editor"]),
        )
        self.answers(question="close")
        self.assertIsNone(self.gnome("ActivateResult", "gimp", ["gimp"], 1))
        self.wait_until(lambda: "question" in self.windows())
        self.wait_until(lambda: not self.processes("open gimp"))
        os.unlink(self.path("windows"))
        self.assertIsNone(self.krunner("Run", "krita", ""))
        self.wait_until(lambda: "question" in self.windows())
        self.wait_until(lambda: not self.processes("open krita"))
        self.assertNotIn("download", self.steps())
        self.assertEqual(self.read("started"), "")

    @test_open.needs_window
    def test_accepted_app_starts_at_once(self):
        self.scenario["download"] = {"install": self.ready_made, "to": self.outpath}
        self.write_json("scenario.json", self.scenario)
        self.assertIsNone(self.krunner("Run", "gimp", ""))
        self.wait_until(lambda: self.read("started"))
        steps = self.steps()
        windows = self.windows()
        self.assertEqual(windows.count("question"), 1)
        self.assertIn("download", steps)

        matches = self.krunner("Match", "gimp")
        self.assertTrue(matches[0][5]["subtext"][1].startswith("Ready · "))
        self.assertIsNone(self.gnome("ActivateResult", "gimp", ["gimp"], 1))
        self.wait_until(lambda: self.read("started").count("viewer") == 2)
        # No window, and Nix is not even asked
        self.assertEqual(self.windows(), windows)
        self.assertEqual(self.steps(), steps)

    @test_open.needs_window
    def test_the_app_gets_no_language_from_python(self):
        app = "#!/bin/sh\necho ${LC_CTYPE-none} >$FAKE_BASE/language\n"
        self.write(f"{self.ready_made}/bin/viewer", app, 0o755)
        self.assertIsNone(self.krunner("Run", "gimp", ""))
        self.wait_until(lambda: self.read("language"))
        self.assertEqual(self.read("language"), "none\n")

    @test_open.needs_window
    def test_launch_search_shows_a_list(self):
        self.answers(list="pick gimp", question="close")
        self.assertIsNone(self.gnome("LaunchSearch", ["photo", "editor"], 1))
        self.wait_until(lambda: "question" in self.windows())
        self.assertEqual(self.windows()[0], "list")
        self.assertNotIn("download", self.steps())

    @test_open.needs_window
    def test_flatnix_is_explained(self):
        os.mkdir(self.path("flatnix"))
        self.write("flatnix/apps.json", "{}")
        self.assertIsNone(self.gnome("ActivateResult", "gimp", [], 1))
        self.wait_until(lambda: "error" in self.windows())
        self.assertEqual(self.steps(), [])
        self.assertNotIn("question", self.windows())

    # Hostile input

    def test_hostile_ids_start_nothing(self):
        for attribute in HOSTILE_IDS:
            with self.subTest(attribute[:30]):
                self.assertIn(
                    "InvalidArgs", self.gnome("ActivateResult", attribute, [], 0)
                )
                self.assertIn("InvalidArgs", self.krunner("Run", attribute, ""))
        self.assertEqual(self.gnome("GetResultMetas", HOSTILE_IDS), [])
        metas = self.gnome("GetResultMetas", ["gimp"] * 50_000)
        self.assertEqual(len(metas), 1)
        time.sleep(0.5)
        self.assertEqual((self.windows(), self.steps()), ([], []))

    def test_hostile_terms(self):
        self.gnome("GetInitialResultSet", ["gimp"])
        pid = self.pid()
        for terms in HOSTILE_TERMS:
            with self.subTest(str(terms[:2])[:30]):
                self.assertIsInstance(self.gnome("GetInitialResultSet", terms), list)
                self.assertIsInstance(
                    self.gnome("GetSubsearchResultSet", ["?"], terms), list
                )
                query = " ".join(terms)
                self.assertIsInstance(self.krunner("Match", query), list)
        self.assertEqual(self.pid(), pid)
        self.assertEqual((self.windows(), self.steps()), ([], []))

    def test_wrong_calls(self):
        for expected, call in {
            "UnknownMethod": (service.GNOME, "Remove"),
            "UnknownInterface": ("org.example.Other", "Match"),
            "InvalidArgs": (service.KRUNNER, "Match", "as", (["gimp"],)),
        }.items():
            self.assertIn(expected, self.ask(*call))
        self.assertIn("InvalidArgs", self.ask(service.KRUNNER, "Run", "s", ("gimp",)))
        self.assertIn("InvalidArgs", self.ask(service.KRUNNER, "Match"))
        # A method of Python, not of the interface
        self.assertIn("UnknownMethod", self.ask(service.GNOME, "start", "s", ("x",)))
        self.assertIn(
            "UnknownObject", self.ask(service.KRUNNER, "Match", "s", ("a",), "/other")
        )
        self.assertTrue(self.ask(None, "Match", "s", ("gimp",)))  # without interface

    def test_huge_message_ends_only_this_service(self):
        self.gnome("GetInitialResultSet", ["gimp"])
        pid = self.pid()
        self.assertIn("NoReply", self.krunner("Match", "x" * 5_000_000))
        self.assertIn("gimp", self.gnome("GetInitialResultSet", ["gimp"]))
        self.assertNotEqual(self.pid(), pid)

    # The process

    def test_only_one_service(self):
        self.gnome("GetInitialResultSet", ["gimp"])
        address = self.connection.sock.getpeername()
        address = address if isinstance(address, str) else "\0" + address[1:].decode()
        done = subprocess.run(
            [sys.executable, "-I", self.path("program/main.py"), "service"],
            check=False,
            env={
                **self.environment,
                "DBUS_SESSION_BUS_ADDRESS": f"unix:path={address}",
            },
            capture_output=True,
            text=True,
            timeout=test_run.WAIT,
        )
        self.assertEqual(done.returncode, 1)
        self.assertIn("running already", done.stderr)

    def test_no_window_libraries(self):
        self.gnome("GetInitialResultSet", ["gimp"])
        maps = Path(f"/proc/{self.pid()}/maps").read_text()
        for library in ("libgtk", "libgdk", "libQt", "libwayland", "libX11"):
            self.assertNotIn(library, maps)


class IdleTest(BusTest):
    """The same bus, with a service that ends quickly."""

    IDLE = 0.3

    # Not again what BusTest has tested
    for _name in [name for name in dir(BusTest) if name.startswith("test_")]:
        locals()[_name] = None
    del _name

    def is_running(self, pid):
        with contextlib.suppress(ProcessLookupError):
            os.kill(pid, 0)
            return True
        return False

    def test_ends_and_starts_again(self):
        self.gnome("GetInitialResultSet", ["gimp"])
        pid = self.pid()
        self.assertTrue(self.is_running(pid))
        self.wait_until(lambda: not self.is_running(pid))
        self.assertIsNone(self.pid())
        self.assertIn("gimp", self.gnome("GetInitialResultSet", ["gimp"]))

    def test_no_call_is_lost(self):
        # The pauses are as long as the time until the service ends
        for step in range(20):
            time.sleep(0.25 + step % 10 / 100)
            with self.subTest(step):
                self.assertIn("gimp", self.gnome("GetInitialResultSet", ["gimp"]))

    @test_open.needs_window
    def test_window_outlives_the_service(self):
        self.answers(list=None)
        self.gnome("LaunchSearch", ["gimp"], 0)
        pid = self.pid()
        self.wait_until(lambda: "list" in self.windows())
        self.wait_until(lambda: not self.is_running(pid))
        time.sleep(0.3)
        self.assertEqual(len(self.processes("main.py open --search")), 1)


if __name__ == "__main__":
    unittest.main()
