"""Tests for run.py. A stand-in for Nix answers, so they need no network and no daemon.

python3 -m unittest discover -s search/tests -p test_run.py
"""

import fcntl
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
from pathlib import Path
from unittest import mock

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

import run
import sandbox

import search


def entry(name, **more):
    texts = {"name": name, "generic": "", "description": ""}
    lists = {"keywords": [], "keywords_de": [], "categories": []}
    values = {"unfree": False, "size_upto": None, "needs_module": None, "app_id": None}
    return {**texts, **lists, **values, **more}


HASH = "0123456789abcdfghijklmnpqrsvwxyz"
WAIT = 60  # seconds, for a busy machine

# Every command of the stand-in writes a line to calls, then does what the file
# scenario.json says.
FAKE_NIX = r"""
import json, os, shutil, signal, subprocess, sys, time
base = os.environ["FAKE_BASE"]
tool, args = os.path.basename(sys.argv[0]), sys.argv[1:]
if tool == "nix-instantiate":
    step = "lookup"
elif tool == "nix":
    step = "metadata"
elif tool == "flatnix":
    step = "probe" if args[-1] == "/nonexistent#app" else "wrap"
elif "--hash" in args:
    step = "hash"
elif "--references" in args:
    step = "references"
elif "--add" in args:
    step = "add"
elif "--dry-run" in args:
    step = "dry"
elif "--check-validity" in args:
    step = "valid"
elif "--add-root" in args:
    step = "root"
else:
    step = "download"
with open(base + "/calls", "a") as calls:
    calls.write(json.dumps([step, args]) + "\n")
with open(base + "/environment-" + step, "w") as file:
    json.dump(dict(os.environ), file)

def stopped(*_):
    with open(base + "/stopped", "a") as file:
        file.write(step + "\n")
    os._exit(1)
signal.signal(signal.SIGTERM, stopped)

with open(base + "/scenario.json") as file:
    scenario = json.load(file).get(step, {})
if step == "valid":
    path = args[args.index("--check-validity") + 1]
    if os.path.exists(path + "/incomplete"):
        sys.exit(f"error: path '{path}' is not valid")
    sys.exit(0)
if step == "root":
    time.sleep(scenario.get("sleep", 0))
    link = args[args.index("--add-root") + 1]
    if os.path.lexists(link):
        os.unlink(link)
    os.symlink(args[args.index("--realise") + 1], link)
    sys.exit(0)
if step == "hash":
    print("sha256:" + "0" * 52)
    sys.exit(0)
if step == "add":
    flake = base + "/store/" + "f" * 32 + "-deferred-apps-sandbox"
    shutil.rmtree(flake, ignore_errors=True)
    shutil.copytree(args[-1], flake)
    if scenario.get("change"):
        open(flake + "/flake.nix", "a").write("# changed")
    print(flake)
    sys.exit(0)
if step == "references":
    # Written by the stand-in of flatnix, only for what it has built
    print(open(args[-1] + "-references").read())
    sys.exit(0)
if step == "probe":
    print(scenario.get("message", "flatnix run: /nonexistent: No such file"))
    sys.exit(1)
if step == "wrap" and scenario.get("child"):
    # Like flatnix, which runs Nix
    child = f"import os, time; open({base!r} + '/child', 'w').write(str(os.getpid())); time.sleep(60)"
    child = subprocess.Popen([sys.executable, "-c", child])
if step == "wrap" and not scenario.get("lines"):
    with open(args[-1].removeprefix("path:") + "/request.json") as file:
        request = json.load(file)
    program = request["program"]
    app_id = "org.flatnix.run.x"
    if "--app-id" in args:
        app_id = args[args.index("--app-id") + 1]
    # Each setting of flatnix gives another wrapper
    letter = os.path.basename(os.path.dirname(os.path.realpath(sys.argv[0])))
    wrapper = f"{base}/store/{letter * 32}-wrapper"
    if not os.path.exists(wrapper):
        os.makedirs(wrapper + "/bin")
        os.mkdir(wrapper + "/nix-support")
        with open(f"{wrapper}/bin/{program}", "w") as file:
            file.write(f'#!/bin/sh\nFAKE_SANDBOX={app_id} exec {request["outpath"]}/bin/{program} "$@"\n')
        os.chmod(f"{wrapper}/bin/{program}", 0o755)
        group = {"appId": app_id, "bins": [program]}
        with open(wrapper + "/nix-support/flatnix-manifest.json", "w") as file:
            json.dump({"decision": "wrapped", "groups": [group]}, file)
        with open(wrapper + "-references", "w") as file:
            file.write(request["outpath"] + "\n")
    print("building the wrapper", file=sys.stderr)
    time.sleep(scenario.get("sleep", 0))
    print(f"{wrapper}/bin/{program}")
    sys.exit(0)
for line in scenario.get("before", []):
    print(line, flush=True)
time.sleep(scenario.get("sleep", 0))
if scenario.get("install"):
    os.rename(scenario["install"], scenario["to"])
for line in scenario.get("lines", []):
    print(line, flush=True)
sys.exit(scenario.get("status", 0))
"""

# Runs run.py with another store, index and flatnix marker
DRIVER = r"""
import json, os, sys
base = os.environ["FAKE_BASE"]
sys.path.insert(0, sys.argv[1])
import run
run.STORE_DIR = base + "/store"
sandbox = run.sandbox
sandbox.SYSTEM_DIRECTORY = base + "/flatnix"
sandbox.SYSTEM_COMMAND = base + "/system/flatnix"
sandbox.FLATNIX = os.environ.get("FAKE_FLATNIX", "")
sandbox.SYSTEM_NIX = base + "/conf"
sandbox.CONFIG = os.environ.get("FAKE_CONFIG", "")
sandbox.NIX_DIRECTORIES = [base + "/bin"]
sandbox.DIRECTORIES = [base + "/missing/{uid}", base + "/safe"]
sandbox.PASSED_ON.append("FAKE_BASE")
run.search.INDEX = base + "/index.json"
if os.environ.get("FAKE_NO_SPACE"):
    run.FREE_SPACE_LEFT = 1 << 62
run.CANCEL_GRACE = float(os.environ.get("FAKE_GRACE") or run.CANCEL_GRACE)
if os.environ.get("FAKE_SLOW_DISK"):
    note_start = run.Lock.note_start
    def slowly(lock):
        note_start(lock)
        open(base + "/noted", "w").close()
        run.time.sleep(1)
    run.Lock.note_start = slowly
sys.exit(run.main(sys.argv[2:]))
"""

OFFLINE = (
    "warning: unable to download 'https://cache.nixos.org/nix-cache-info': "
    "Could not resolve hostname (6) Could not resolve host: cache.nixos.org"
)
REFUSED = "don't know how to build these paths:"


def log(**fields):
    return "@nix " + json.dumps(fields)


class Case(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(
            prefix="deferred-apps-test-",
            ignore_cleanup_errors=True,  # a stopped process can still be writing
        )
        self.addCleanup(directory.cleanup)
        self.base = os.path.realpath(directory.name)
        self.store = self.path("store")
        for name in ("bin", "store", "home", "conf", "nixpkgs"):
            os.mkdir(self.path(name))
        for tool in ("nix", "nix-store", "nix-instantiate"):
            self.write(f"bin/{tool}", f"#!{sys.executable} -I\n{FAKE_NIX}", 0o755)
        self.write("driver.py", DRIVER)
        self.write("nixpkgs/default.nix", "")
        self.source = self.new_nixpkgs("a")
        self.write_json(
            "index.json",
            {
                "apps": {
                    "viewer": entry("Viewer"),
                    "vendor.app": entry("Vendor", unfree=True),
                    "steam": entry(
                        "Steam", unfree=True, needs_module="programs.steam.enable"
                    ),
                }
            },
        )
        self.environment = {
            "PATH": self.path("bin") + ":" + os.environ["PATH"],
            "HOME": self.path("home"),
            "NIX_CONF_DIR": self.path("conf"),
            "NIX_PATH": "nixpkgs=/wrong",
            "NIXPKGS_ALLOW_INSECURE": "1",
            "FAKE_BASE": self.base,
        }
        self.scenario = {}
        self.app()

    # Files

    def path(self, *parts):
        return os.path.join(self.base, *parts)

    def write(self, name, text, mode=0o644):
        with open(self.path(name), "w") as file:
            file.write(text)
        os.chmod(self.path(name), mode)

    def write_json(self, name, value):
        # At once: a stand-in of another start may be reading it
        self.write(name + ".new", json.dumps(value))
        os.replace(self.path(name + ".new"), self.path(name))

    def read(self, name):
        try:
            with open(self.path(name)) as file:
                return file.read()
        except FileNotFoundError:
            return ""

    def new_nixpkgs(self, letter):
        """Point the registry to a nixpkgs in the store."""
        path = f"{self.store}/{letter * 32}-source"
        os.mkdir(path)
        self.write(f"{path}/default.nix", "")
        self.write_json(
            "conf/registry.json",
            {
                "version": 2,
                "flakes": [
                    {
                        "from": {"type": "indirect", "id": "nixpkgs"},
                        "to": {"type": "path", "path": path, "rev": letter * 40},
                    }
                ],
            },
        )
        return path

    def app(
        self,
        name="viewer",
        unfree=False,
        program="viewer",
        files=("viewer",),
        version="1",
    ):
        """Set what the lookup finds and what the download delivers."""
        self.outpath = f"{self.store}/{HASH}-{name}-{version}"
        self.drv = f"{self.store}/{HASH}-{name}-{version}.drv"
        self.ready_made = self.path(f"parts-{name}-{version}")
        os.makedirs(self.ready_made + "/bin")
        for file in files:
            self.write(
                f"{self.ready_made}/bin/{file}",
                textwrap.dedent(
                    f"""\
                    #!/bin/sh
                    echo "{file} {version}${{FAKE_SANDBOX:+ in $FAKE_SANDBOX}}" >>"$FAKE_BASE/started"
                    # Without another process: bash blocks signals while it starts one
                    while read -r line; do
                      case "$line" in Sig[BI][lg][kn]:*) echo "$line" ;; esac
                    done </proc/$$/status >"$FAKE_BASE/signals"
                    [ $# = 0 ] || printf '%s\\0' "$@" >>"$FAKE_BASE/arguments"
                    echo text of the app
                    echo $$ >"$FAKE_BASE/app-pid"
                    [ -z "$FAKE_APP_RUNS" ] || exec sleep 60
                    """
                ),
                0o755,
            )
        self.write(self.drv, 'Derive([("out","/x","","")],')
        self.found = {
            "status": "ok",
            "name": name,
            "version": version,
            "description": "Shows things",
            "homepage": "https://example.org",
            "unfree": unfree,
            "program": program,
            "outpath": self.outpath,
            "output": "out",
            "drv": self.drv,
            "system": "x86_64-linux",
            "fhs": False,
            "outputs": ["out"],
            "paths": [self.outpath],
        }
        self.scenario["lookup"] = {"lines": [json.dumps(self.found)]}
        self.scenario["dry"] = {
            "lines": [
                "these 3 paths will be fetched (2.0 MiB download, 8.5 MiB unpacked):"
            ]
        }
        if unfree:
            self.scenario["dry"]["lines"].insert(
                0, "these 2 derivations will be built:"
            )
        self.scenario["download"] = {"install": self.ready_made, "to": self.outpath}

    # Running

    def start(self, *arguments, **environment):
        self.write_json("scenario.json", self.scenario)
        process = subprocess.Popen(
            [sys.executable, self.path("driver.py"), os.path.dirname(HERE), *arguments],
            env=self.environment | environment,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        self.addCleanup(self.end, process)
        return process

    @staticmethod
    def end(process):
        if process.poll() is None:
            process.kill()
        process.communicate()

    def finish(self, process):
        output, errors = process.communicate(timeout=WAIT)
        self.assertNotIn("Traceback", errors)
        events = [json.loads(line) for line in output.splitlines()]
        return process.returncode, events

    def run_app(self, *arguments, **environment):
        return self.finish(self.start("--events", *arguments, **environment))

    def accept(self, attribute="viewer"):
        status, events = self.run_app(attribute, "--yes")
        self.assertEqual((status, events[-1]), (0, {"event": "starting"}))

    def calls(self):
        return [json.loads(line) for line in self.read("calls").splitlines()]

    def steps(self):
        return [step for step, _ in self.calls()]

    def forget_calls(self):
        for name in ("calls", "started", "noted"):
            if os.path.exists(self.path(name)):
                os.unlink(self.path(name))

    def wait_until(self, condition):
        deadline = time.monotonic() + WAIT
        while not condition():
            self.assertLess(time.monotonic(), deadline, "it took too long")
            time.sleep(0.01)

    def assert_error(self, code, *arguments, **environment):
        status, events = self.run_app(
            *(arguments or ("viewer", "--yes")), **environment
        )
        self.assertEqual((status, events[-1]["event"]), (1, "error"), events)
        self.assertEqual(events[-1]["code"], code, events[-1])
        self.assertTrue(events[-1]["message"].endswith("."))
        self.assertNotIn("\n", events[-1]["message"])
        self.assertEqual(self.read("started"), "")
        return events


class Start(Case):
    def test_first_start(self):
        status, events = self.run_app("viewer", "--yes")
        self.assertEqual(status, 0)
        self.assertEqual(
            [e["event"] for e in events], ["lookup", "plan", "progress", "starting"]
        )
        plan = events[1]
        self.assertEqual(plan["download_bytes"], 2 * 1024**2)
        self.assertEqual(plan["outpath"], self.outpath)
        self.assertEqual(plan["nixpkgs"], "a" * 40)
        self.assertIsNone(plan["warning"])
        self.assertIs(plan["will_build"], False)
        self.assertEqual(self.read("started"), "viewer 1\n")
        self.assertEqual(
            os.readlink(self.path("home/.local/state/deferred-apps/get/roots/viewer")),
            self.outpath,
        )

    def test_nothing_happens_without_consent(self):
        status, events = self.run_app("viewer")
        self.assertEqual((status, events[-1]["event"]), (10, "plan"))
        self.assertEqual(self.steps(), ["lookup", "dry"])
        self.assertEqual(self.read("started"), "")
        self.assertFalse(os.path.exists(self.path("home/.local/state")))

    def test_an_app_on_disk_also_needs_consent(self):
        os.rename(self.ready_made, self.outpath)
        status, events = self.run_app("viewer")
        self.assertEqual((status, events[-1]["download_bytes"]), (10, 0))

    def test_second_start_does_not_ask_nix(self):
        self.accept()
        self.forget_calls()
        status, events = self.run_app("viewer")
        self.assertEqual((status, events), (0, [{"event": "starting"}]))
        self.assertEqual(self.steps(), [])
        self.assertEqual(self.read("started"), "viewer 1\n")

    def test_the_lookup_is_remembered(self):
        self.run_app("viewer")
        self.accept()
        self.assertEqual(self.steps().count("lookup"), 1)

    def test_unfree(self):
        self.app("vendor", unfree=True)
        self.write(self.drv, 'Derive([("out","/x","sha256","abc")],')
        self.scenario["download"]["before"] = [
            log(action="start", id=1, type=105, fields=[self.drv], text="building"),
            log(action="stop", id=1),
        ]
        status, events = self.run_app("vendor.app", "--yes")
        plan = events[1]
        self.assertEqual((status, plan["unfree"], plan["will_build"]), (0, True, True))
        self.assertIsNone(plan["download_bytes"])
        progress = [e for e in events if e["event"] == "progress"]
        self.assertEqual({e["percent"] for e in progress}, {None})
        self.assertIn("Fetching from the vendor", [e["text"] for e in progress])
        for step, arguments in self.calls():
            if step in ("dry", "download"):
                self.assertIn(self.drv + "!out", arguments)

    def test_an_app_that_became_unfree_is_asked_for_again(self):
        self.accept()
        self.new_nixpkgs("b")
        self.app(unfree=True, version="2")
        self.assertEqual(self.run_app("viewer")[0], 10)

    def test_percentage(self):
        self.scenario["download"]["before"] = [
            log(action="start", id=7, type=100, fields=[]),
            log(action="result", id=1, type=106, fields=[100, 200]),
            log(action="result", id=7, type=105, fields=[50, 200, 0, 0]),
            log(action="result", id=7, type=105, fields=[200, 200, 0, 0]),
            "@nix not json",
            log(action="result", id=7, type=105),
        ]
        _, events = self.run_app("viewer", "--yes")
        percent = [e["percent"] for e in events if e["event"] == "progress"]
        self.assertEqual(percent, [0, 25, 99])

    def test_wrong_program_name(self):
        for program in ("other", None, "../../bin/other"):
            with self.subTest(program=program):
                self.app(
                    f"viewer-{program and len(program)}",
                    program=program,
                    files=("right", "x"),
                )
                os.makedirs(self.ready_made + "/share/applications")
                self.write(
                    self.ready_made + "/share/applications/a.desktop",
                    "[Desktop Entry]\nExec=right %U\n",
                )
                self.write_json(
                    "index.json", {"apps": {self.found["name"]: entry("Viewer")}}
                )
                self.assertEqual(self.run_app(self.found["name"], "--yes")[0], 0)
        self.assertEqual(self.read("started"), "right 1\n" * 3)

    def test_window_before_command_line_tool(self):
        for name, main, expected in (
            ("tool", "cli", "window"),
            ("office", "suite", "suite"),
        ):
            with self.subTest(name):
                self.forget_calls()
                self.app(name, program=main, files=("cli", "suite", "window"))
                os.makedirs(self.ready_made + "/share/applications")
                entries = {"a": "window", "b": "suite"} if name == "office" else {}
                for file, program in (entries or {"a": "window"}).items():
                    self.write(
                        f"{self.ready_made}/share/applications/{file}.desktop",
                        f"[Desktop Entry]\nExec={program} %U\n",
                    )
                self.write_json("index.json", {"apps": {name: entry("X")}})
                self.assertEqual(self.run_app(name, "--yes")[0], 0)
                self.assertEqual(self.read("started"), f"{expected} 1\n")

    # With files

    def entry_for_files(self, command, directory=None):
        directory = f"{directory or self.ready_made}/share/applications"
        os.makedirs(directory, exist_ok=True)
        self.write(f"{directory}/x.desktop", f"[Desktop Entry]\nExec={command}\n")

    def arguments_of_the_app(self):
        return self.read("arguments").split("\0")[:-1]

    def test_files(self):
        self.entry_for_files("env A=b viewer --open %F")
        files = ["/x/a b.ods", "/x/$(id);'\"`.ods", "/x/new\nline", "/x/--yes", "/x/%U"]
        flags = [flag for file in files for flag in ("--file", file)]
        self.assertEqual(self.run_app("viewer", *flags)[0], run.EXIT_NOT_ACCEPTED)
        self.assertEqual(self.read("started"), "")
        self.assertEqual(self.run_app("viewer", "--yes", *flags)[0], 0)
        self.assertEqual(self.arguments_of_the_app(), ["--open", *files])
        # The second start asks nothing, and one without files has no arguments
        os.unlink(self.path("arguments"))
        self.assertEqual(self.run_app("viewer", "--file", "/x/b")[0], 0)
        self.assertEqual(self.arguments_of_the_app(), ["--open", "/x/b"])
        os.unlink(self.path("arguments"))
        self.assertEqual(self.run_app("viewer")[0], 0)
        self.assertEqual(self.read("arguments"), "")

    def test_relative_file(self):
        self.assertEqual(self.run_app("viewer", "--yes", "--file=-x.ods")[0], 0)
        self.assertEqual(self.arguments_of_the_app(), [os.path.abspath("-x.ods")])

    def test_app_that_takes_one_file(self):
        self.entry_for_files("viewer %u")
        status, _ = self.run_app("viewer", "--yes", "--file", "/x/a", "--file", "/x/b")
        self.assertEqual(status, 0)
        self.wait_until(lambda: len(self.arguments_of_the_app()) == 2)
        self.assertEqual(
            sorted(self.arguments_of_the_app()), ["file:///x/a", "file:///x/b"]
        )
        self.assertEqual(self.read("started"), "viewer 1\n" * 2)

    def test_entry_of_another_program(self):
        self.entry_for_files("other --wrong %U")
        self.assertEqual(self.run_app("viewer", "--yes", "--file", "/x/a")[0], 0)
        self.assertEqual(self.arguments_of_the_app(), ["/x/a"])

    def test_the_app_gets_a_clean_process(self):
        process = self.start("viewer", "--yes", "--events")
        _, events = self.finish(process)
        # Its text is not among the events, see also finish
        self.assertEqual(events[-1], {"event": "starting"})
        self.assertEqual(int(self.read("app-pid")), process.pid)
        ours = (*run.STOP_SIGNALS, signal.SIGPIPE, signal.SIGXFSZ)
        lines = self.read("signals").splitlines()
        self.assertEqual([line.split()[0] for line in lines], ["SigBlk:", "SigIgn:"])
        for line in lines:
            for number in ours:
                self.assertFalse(int(line.split()[1], 16) >> (number - 1) & 1, line)

    def test_nohup(self):
        """The app outlives the terminal, and so does a download."""
        before = signal.signal(signal.SIGHUP, signal.SIG_IGN)
        self.addCleanup(signal.signal, signal.SIGHUP, before)
        self.scenario["download"]["sleep"] = 1
        process = self.start("viewer", "--yes")
        self.wait_until(lambda: "download" in self.steps())
        process.send_signal(signal.SIGHUP)
        self.assertEqual(process.wait(WAIT), 0)
        self.assertEqual(self.read("started"), "viewer 1\n")
        ignored = int(self.read("signals").splitlines()[1].split()[1], 16)
        self.assertTrue(ignored >> (signal.SIGHUP - 1) & 1)

    def test_nix_gets_a_clean_environment(self):
        self.run_app("viewer")
        environment = json.loads(self.read("environment-lookup"))
        self.assertNotIn("NIX_PATH", environment)
        self.assertNotIn("NIXPKGS_ALLOW_INSECURE", environment)

    def test_text_for_people(self):
        process = self.start("viewer")
        output, errors = process.communicate(timeout=WAIT)
        self.assertEqual((process.returncode, output), (10, ""))
        self.assertIn("Shows things", errors)
        self.assertIn("--yes", errors)

    def test_a_package_cannot_add_lines(self):
        fake = "\nnixpkgs: 0123456"
        for key in ("name", "version", "description", "homepage"):
            with self.subTest(key):
                self.scenario["lookup"]["lines"] = [
                    json.dumps(self.found | {key: "1" + fake})
                ]
                shutil.rmtree(self.path("home/.cache"), ignore_errors=True)
                _, errors = self.start("viewer").communicate(timeout=WAIT)
                self.assertIn("1 nixpkgs: 0123456", errors)
                self.assertEqual(errors.count("\nnixpkgs: "), 1)


class Expiry(Case):
    def test_new_nixpkgs(self):
        self.accept()
        self.forget_calls()
        self.new_nixpkgs("b")
        self.app(version="2")
        status, events = self.run_app("viewer")
        # The consent was for the other version
        self.assertEqual(status, 10)
        self.assertEqual([e["event"] for e in events], ["lookup", "plan"])
        self.assertEqual(self.steps(), ["lookup", "dry"])
        self.assertEqual(self.read("started"), "")

    def test_another_package_under_the_same_name(self):
        for on_disk in (False, True):
            with self.subTest(on_disk=on_disk):
                self.new_nixpkgs("c" if on_disk else "b")
                self.app(version=f"1{on_disk}")
                self.accept()
                self.forget_calls()
                self.new_nixpkgs("e" if on_disk else "d")
                self.app("other-thing", version=f"9{on_disk}")
                if on_disk:
                    os.rename(self.ready_made, self.outpath)
                self.assertEqual(self.run_app("viewer")[0], 10)
                self.assertEqual(self.read("started"), "")

    def test_new_nixpkgs_with_the_same_app(self):
        self.accept()
        self.forget_calls()
        self.new_nixpkgs("b")
        status, events = self.run_app("viewer")
        self.assertEqual(status, 0)
        self.assertEqual([e["event"] for e in events], ["lookup", "starting"])
        self.assertEqual(self.read("started"), "viewer 1\n")

    def test_new_nixpkgs_without_network(self):
        self.accept()
        self.forget_calls()
        self.new_nixpkgs("b")
        self.app(version="2")
        self.scenario["dry"] = {"lines": [OFFLINE, REFUSED]}
        self.assertEqual(self.run_app("viewer")[0], 0)
        self.assertEqual(self.read("started"), "viewer 1\n")

    def test_new_nixpkgs_and_a_cache_that_breaks_off(self):
        self.accept()
        self.forget_calls()
        self.new_nixpkgs("b")
        self.app(version="2")
        error = "error: unable to download 'x.narinfo': HTTP error 503"
        self.scenario["dry"] = {"lines": [error], "status": 1}
        self.assertEqual(self.run_app("viewer")[0], 0)
        self.assertEqual(self.read("started"), "viewer 1\n")

    def test_new_nixpkgs_that_cannot_be_used_now(self):
        """The accepted version starts, also with --yes and from the window."""
        self.accept()
        self.new_nixpkgs("b")
        self.app(version="2")
        daemon = "error: cannot connect to socket at '/x': Connection refused"
        full = "error: writing to file: No space left on device"
        for step, line, settings in (
            ("lookup", daemon, {}),
            ("lookup", full, {}),
            ("dry", daemon, {}),
            ("dry", full, {}),
            (None, None, {"FAKE_NO_SPACE": "1"}),
        ):
            with self.subTest(step=step, line=line):
                before, self.scenario = self.scenario, dict(self.scenario)
                if step:
                    self.scenario[step] = {"lines": [line], "status": 1}
                self.write("started", "")
                self.forget_calls()
                status, events = self.run_app("viewer", "--yes", **settings)
                self.assertEqual((status, events[-1]["event"]), (0, "starting"), events)
                self.assertEqual(self.read("started"), "viewer 1\n")
                self.assertNotIn("download", self.steps())
                self.scenario = before

    def test_the_reason_for_the_accepted_version(self):
        self.accept()
        self.new_nixpkgs("b")
        self.app(version="2")
        _, events = self.run_app("viewer", "--yes", FAKE_NO_SPACE="1")
        self.assertEqual(
            [e["text"] for e in events if e["event"] == "progress"],
            [
                (
                    "There is not enough free space on the disk."
                    " Starting the version that is already here"
                )
            ],
        )

    def test_no_space_while_another_start_downloads(self):
        """The other download has used the space. Its version starts, not the old one."""
        self.accept()
        self.new_nixpkgs("b")
        self.app(version="2")
        self.write("started", "")
        path = self.path("home/.local/state/deferred-apps/get/locks/viewer.lock")
        with open(path, "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            start = self.start("--events", "viewer", "--yes", FAKE_NO_SPACE="1")
            for line in start.stdout:
                event = json.loads(line)
                if event["event"] == "progress":
                    break
            self.assertEqual(event["text"], "Waiting for a download that is running")
        start.communicate(timeout=WAIT)
        self.assertEqual(self.read("started"), "")

    def test_new_nixpkgs_with_a_problem(self):
        """The accepted version does not hide what is wrong with the app."""
        self.accept()
        self.new_nixpkgs("b")
        self.write("started", "")
        for line, code in (
            ("error: Package 'x' is marked as insecure, refusing.", "insecure"),
            ("error: 'viewer' has been removed as it is broken", "missing"),
            (
                (
                    "warning: cannot write: No space left on device\n"
                    "error: Package 'x' is marked as insecure, refusing."
                ),
                "insecure",
            ),
        ):
            with self.subTest(code=code):
                self.scenario["lookup"] = {"lines": [line], "status": 1}
                self.assert_error(code)

    def test_no_space_after_the_question(self):
        shown = self.accept_the_new_version_while(lambda: self.new_nixpkgs("b"))
        self.write("started", "")
        self.assert_error("disk", "viewer", "--accept", shown, FAKE_NO_SPACE="1")

    def accept_the_new_version_while(self, before):
        """Version 1 is accepted and on disk, the question was about version 2."""
        self.accept()
        self.forget_calls()
        before()
        self.app(version="2")
        return self.outpath

    def test_no_network_after_the_question(self):
        shown = self.accept_the_new_version_while(lambda: self.new_nixpkgs("b"))
        for lines in ([OFFLINE, REFUSED], [REFUSED]):
            with self.subTest(lines=lines):
                self.scenario["dry"] = {"lines": lines}
                status, events = self.run_app("viewer", "--accept", shown)
                self.assertEqual((status, events[-1]["event"]), (1, "error"))
        self.assertEqual(self.read("started"), "")

    def test_accepted_path_is_not_the_one_on_disk(self):
        shown = self.accept_the_new_version_while(lambda: None)
        # nixpkgs has version 1 again. That is another question.
        status, events = self.run_app("viewer", "--accept", shown)
        self.assertEqual((status, events[-1]["event"]), (10, "plan"))
        self.assertNotEqual(events[-1]["outpath"], shown)
        self.assertEqual(self.read("started"), "")

    def test_garbage_collected(self):
        self.accept()
        self.forget_calls()
        os.rename(self.outpath, self.ready_made)
        self.assertEqual(self.run_app("viewer")[0], 10)
        self.assertEqual(self.steps(), ["dry"])
        self.assertEqual(self.run_app("viewer", "--accept", self.outpath)[0], 0)

    def test_derivation_garbage_collected(self):
        self.app("vendor", unfree=True)
        self.run_app("vendor.app")
        os.unlink(self.drv)
        self.run_app("vendor.app")
        self.assertEqual(self.steps().count("lookup"), 2)

    def test_not_pinned(self):
        self.environment["DEFERRED_APPS_NIXPKGS"] = self.path("nixpkgs")
        _, events = self.run_app("viewer")
        self.assertIn("not pinned", events[-1]["warning"])
        self.accept()
        self.assertEqual(self.steps().count("lookup"), 1)
        for directory in (".cache", ".local/state"):
            for parent, _, files in os.walk(self.path("home", directory)):
                for file in (f for f in files if f.endswith(".json")):
                    with open(os.path.join(parent, file)) as handle:
                        value = json.load(handle)
                    value["time"] -= 2 * run.DAY
                    self.write_json(os.path.join(parent, file), value)
        self.run_app("viewer")
        self.assertEqual(self.steps().count("lookup"), 2)

    def test_damaged_files(self):
        self.accept()
        for text in (
            "",
            "[]",
            "{}",
            '{"outpath": "/bin", "program": "sh", "unfree": false}',
            "[" * 200_000,
            json.dumps({**self.found, "time": 10**400, "key": "x"}),
        ):
            with self.subTest(text=text):
                self.write(
                    "home/.local/state/deferred-apps/get/accepted/viewer.json", text
                )
                cache = self.path("home/.cache/deferred-apps/get")
                self.write(f"{cache}/{os.listdir(cache)[0]}/viewer.json", text)
                status, _ = self.run_app("viewer")
                # The last one is right apart from its time, which a pinned
                # nixpkgs does not need
                self.assertEqual(status, 0 if "time" in text else 10)

    def test_huge_time(self):
        nixpkgs = run.Nixpkgs("x", "x", "x", pinned=False)
        for when in (10**400, -(10**400), float("nan"), float("inf"), None, "1"):
            self.assertFalse(run.is_recent(nixpkgs, when))
        self.assertTrue(run.is_recent(nixpkgs, time.time() - 60))

    def test_named_pipe_instead_of_a_file(self):
        os.mkfifo(self.path("pipe"))
        self.assertIsNone(run.read_json(self.path("pipe")))

    def test_ready(self):
        environment = {
            name: value for name, value in self.environment.items() if name != "PATH"
        }
        # Empty counts as not set
        for name in ("XDG_STATE_HOME", "XDG_CACHE_HOME", "XDG_CONFIG_HOME"):
            environment[name] = ""
        with (
            mock.patch.dict(os.environ, environment),
            mock.patch.object(run, "STORE_DIR", self.store),
            # The computer that runs the tests may have flatnix
            mock.patch.object(sandbox, "SYSTEM_DIRECTORY", self.path("flatnix")),
        ):
            self.assertEqual(run.ready_attributes(), set())
            self.accept()
            self.assertEqual(run.ready_attributes(), {"viewer"})
            # A relative path counts as not set, too
            with mock.patch.dict(os.environ, {"XDG_STATE_HOME": "relative"}):
                self.assertEqual(search.ready_attributes(), {"viewer"})
            os.rename(self.outpath, self.ready_made)
            self.assertEqual(run.ready_attributes(), set())
            os.rename(self.ready_made, self.outpath)
            self.new_nixpkgs("b")
            self.assertEqual(run.ready_attributes(), set())


class Errors(Case):
    def answer(self, step, *lines, status=1):
        self.scenario[step] = {"lines": list(lines), "status": status}

    def test_hostile_attributes(self):
        attributes = (
            ["", ".", "..", "viewer.", ".viewer", "a..b", "viewer\n", "viewer\0"]
            + [
                "../../etc/passwd",
                "/nix/store/x",
                "viewer;id",
                "$(id)",
                "`id`",
                "vi ewer",
            ]
            + [
                'a" + b',
                "a${b}",
                "nixpkgs#viewer",
                "github:a/b",
                "1abc",
                "vïewer",
                "a" * 201,
            ]
            + ["unknown", "viewer.meta"]
        )
        for attribute in attributes:
            with self.subTest(attribute=attribute):
                with (
                    self.assertRaises(run.Failure) as caught,
                    mock.patch.object(
                        run, "load_index", lambda: {"viewer": entry("Viewer")}
                    ),
                ):
                    run.index_entry(attribute)
                self.assertEqual(caught.exception.code, "not-in-index")
                if "\0" not in attribute:
                    self.assert_error("not-in-index", "--yes", "--", attribute)
        self.assertEqual(self.steps(), [])

    def test_attribute_is_only_an_argument(self):
        self.run_app("viewer")
        arguments = self.calls()[0][1]
        self.assertEqual(arguments[-3:], ["--argstr", "attribute", "viewer"])
        self.assertEqual(arguments[arguments.index("--expr") + 1], run.LOOKUP)

    def test_needs_module(self):
        events = self.assert_error("needs-module", "steam", "--yes")
        self.assertIn("programs.steam.enable = true;", events[-1]["details"])
        self.assertIn("nixpkgs.config.allowUnfree = true;", events[-1]["details"])
        self.assertEqual(self.steps(), [])

    def test_name_instead_of_the_attribute(self):
        for name in ("Viewer", "Vendor", "vewer"):
            events = self.assert_error("not-in-index", name)
            self.assertIn("Did you mean: deferred-apps open v", events[-1]["details"])

    def test_no_suggestion_without_letters(self):
        for name in ("", "???", "🎬"):
            with self.subTest(name=name):
                events = self.assert_error("not-in-index", "--", name)
                self.assertEqual(events[-1]["details"], "")

    def test_damaged_index(self):
        apps = {"viewer": {"generic": "No name"}}
        for index in ([], {}, {"apps": []}, {"apps": apps}, {"apps": {"viewer": 1}}):
            with self.subTest(index=index):
                self.write_json("index.json", index)
                self.assert_error("failed")

    def test_the_lookup_is_limited(self):
        self.run_app("viewer")
        arguments = " ".join(self.calls()[0][1])
        self.assertIn("--option allow-import-from-derivation false", arguments)
        self.assertIn("--option restrict-eval true", arguments)
        self.assertIn(f"-I nixpkgs={self.source}", arguments)

    def test_the_lookup_has_no_network(self):
        proxies = {"https_proxy": "http://proxy:1", "NO_PROXY": "*", "no_proxy": "*"}
        self.run_app("viewer", **proxies)
        arguments = " ".join(self.calls()[0][1])
        self.assertIn("--option substitute false", arguments)
        environment = json.loads(self.read("environment-lookup"))
        for name in ("http_proxy", "https_proxy", "all_proxy"):
            self.assertEqual(environment[name], run.DEAD_PROXY)
        self.assertNotIn("no_proxy", {name.lower() for name in environment})
        # builtins.getFlake would find git, hg and ssh there
        self.assertFalse(os.path.exists(environment["PATH"]))
        # Everything after it needs the network
        environment = json.loads(self.read("environment-dry"))
        self.assertEqual(environment["PATH"], self.environment["PATH"])
        self.assertLessEqual(proxies.items(), environment.items())

    def test_status_of_the_lookup(self):
        for state, code in (
            ("missing", "missing"),
            ("insecure", "insecure"),
            ("broken", "broken"),
            ("unsupported", "broken"),
            ("?", "failed"),
        ):
            with self.subTest(state=state):
                self.answer(
                    "lookup",
                    json.dumps({"status": state, "details": ["CVE-1"]}),
                    status=0,
                )
                self.assert_error(code)
        self.assertNotIn("dry", self.steps())

    def test_messages_of_the_lookup(self):
        for message, code in (
            ("'viewer' has been removed as it is unmaintained and broken", "missing"),
            (
                "Refusing to evaluate package 'x' because it has problems:\n- broken: x",
                "broken",
            ),
            ("Package 'x' is marked as insecure, refusing to evaluate.", "insecure"),
            ("cannot connect to socket at '/x': Connection refused", "daemon"),
            ("attribute 'x' missing", "failed"),
        ):
            with self.subTest(message=message):
                self.answer(
                    "lookup",
                    "error:",
                    "  … while evaluating",
                    f"       error: {message}",
                )
                self.assert_error(code)

    def test_store_path_from_elsewhere(self):
        for change in (
            {"outpath": "/etc"},
            {"outpath": self.outpath + "/.."},
            {"output": "--x"},
            {"outputs": ["--x"]},
            {"paths": ["/etc"]},
            {"paths": []},
        ):
            with self.subTest(change=change):
                self.answer("lookup", json.dumps(self.found | change), status=0)
                self.assert_error("failed")

    def test_uncached(self):
        # Nix reports success. Nobody may be asked before this is known.
        self.answer("dry", REFUSED, f"  {self.outpath}", status=0)
        for arguments in (("viewer",), ("viewer", "--yes")):
            events = self.assert_error("uncached", *arguments)
            self.assertNotIn("plan", [e["event"] for e in events])
        self.assertNotIn("download", self.steps())

    def test_full_disk_before_the_plan(self):
        # Nix cannot write its cache in the home directory, and goes on without it
        full = "warning: executing SQLite statement 'x': database or disk is full"
        self.answer("dry", full, REFUSED, status=0)
        self.assert_error("disk")

    def test_offline_before_the_plan(self):
        self.answer("dry", OFFLINE, REFUSED, status=0)
        events = self.assert_error("offline")
        self.assertEqual([e["event"] for e in events], ["lookup", "error"])

    def test_cache_that_is_down_before_the_plan(self):
        """The app is in the cache, so nobody should hear that it is not."""
        warning = "warning: unable to download 'https://x/nix-cache-info': {}"
        down = "Failure when receiving data from the peer (56) Connection reset by peer"
        for reason, code in (
            ("HTTP error 503", "interrupted"),
            ("HTTP error 429", "interrupted"),
            (down, "interrupted"),
            ("HTTP error 403", "uncached"),
            ("HTTP error 503; retrying in 1446 ms (attempt 1/5)", "uncached"),
            (
                "HTTP error 503\n\n  response body:\n\n  Busy; retrying in 9 ms",
                "uncached",
            ),
        ):
            with self.subTest(reason=reason):
                self.answer("dry", warning.format(reason), REFUSED, status=0)
                self.assert_error(code)
        # With the setting `fallback`
        error = "error: unable to download 'https://x/a.narinfo': HTTP error 503"
        self.answer("dry", error, REFUSED, status=0)
        self.assert_error("interrupted")
        # Nix would build all of them, such as compilers
        builds = "these 900 derivations will be built:"
        self.app("vendor", unfree=True)
        self.answer("dry", warning.format("HTTP error 503"), builds, status=0)
        self.assert_error("interrupted", "vendor.app", "--yes")
        # Everything it needs is here, and another cache may be down for weeks
        one = "this derivation will be built:"
        self.answer("dry", warning.format("HTTP error 503"), one, status=0)
        self.assertEqual(self.run_app("vendor.app")[0], 10)

    def test_offline_unfree(self):
        self.app("vendor", unfree=True)
        self.answer("dry", OFFLINE, "these 900 derivations will be built:", status=0)
        self.assert_error("offline", "vendor.app", "--yes")

    def test_downloads_turned_off(self):
        self.environment["DEFERRED_APPS_OFFLINE"] = "1"
        events = self.assert_error("offline", "viewer", "--yes")
        self.assertIn("turned off", events[-1]["message"])
        self.assertEqual(self.steps(), ["lookup"])

    def test_one_cache_does_not_answer(self):
        self.scenario["dry"]["lines"].insert(0, OFFLINE)
        self.accept()

    def test_failed_downloads(self):
        no_substituter = (
            "error: path 'x' is required, but there is no substituter that can build it"
        )
        for lines, code in (
            ((OFFLINE, no_substituter), "offline"),
            (("error: unable to download 'x': Could not resolve hostname",), "offline"),
            (("error: writing to file: No space left on device",), "disk"),
            (("error: Cannot build 'x'. Reason: builder failed",), "failed"),
            (("error: unable to download 'x': HTTP error 500",), "interrupted"),
        ):
            with self.subTest(lines=lines):
                self.answer("download", *lines)
                self.assert_error(code)
        self.assertFalse(
            os.path.exists(self.path("home/.local/state/deferred-apps/get/accepted"))
        )

    def test_no_commands_for_the_terminal_in_the_log(self):
        text = "\x1b]0;TITLE\x07\x1b[31;1merror:\x1b[0m broken"
        self.answer("download", log(action="msg", level=0, msg=text))
        events = self.assert_error("failed")
        self.assertEqual(events[-1]["details"], "error: broken")

    def test_download_that_claims_success(self):
        self.answer("download", status=0)
        self.assert_error("failed")

    def test_incomplete_download(self):
        self.write(self.ready_made + "/incomplete", "")
        self.assert_error("failed")

    def test_no_space_before_the_download(self):
        self.assert_error("disk", FAKE_NO_SPACE="1")
        self.assertNotIn("download", self.steps())

    def test_no_program(self):
        self.app("empty", files=("one", "two"))
        self.assert_error("failed")

    def test_program_that_cannot_start(self):
        self.write(
            self.ready_made + "/bin/viewer", "#!/nonexistent/interpreter\n", 0o755
        )
        status, events = self.run_app("viewer", "--yes")
        self.assertEqual(status, 1)
        self.assertEqual([e["event"] for e in events[-2:]], ["starting", "error"])
        # Whoever waited for this start must not count on it
        lock = "home/.local/state/deferred-apps/get/locks/viewer.lock"
        self.assertEqual(self.read(lock), "")

    def test_no_nix(self):
        os.unlink(self.path("bin/nix-instantiate"))
        events = self.assert_error("failed", PATH=self.path("bin"))
        self.assertIn("Nix", events[-1]["message"])

    def test_nixpkgs_that_must_be_downloaded(self):
        self.environment["DEFERRED_APPS_NIXPKGS"] = (
            "github:NixOS/nixpkgs/nixos-unstable"
        )
        self.answer(
            "metadata", "error: unable to download 'x': Could not resolve hostname (6)"
        )
        self.assert_error("offline")
        self.scenario["metadata"] = {"lines": [json.dumps({"path": self.source})]}
        _, events = self.run_app("viewer")
        self.assertIn("not pinned", events[-1]["warning"])

    def test_nixpkgs_reference_that_is_an_option(self):
        self.assert_error("failed", DEFERRED_APPS_NIXPKGS="--expr")
        self.assert_error("failed", DEFERRED_APPS_NIXPKGS="http://[evil")
        self.assertEqual(self.steps(), [])


class Cancel(Case):
    def cancel_during(self, step):
        self.scenario.setdefault(step, {})["sleep"] = 60
        process = self.start("viewer", "--yes", "--events")
        self.wait_until(lambda: step in self.steps())
        time.sleep(0.1)  # the stand-in installs its handler
        process.send_signal(signal.SIGTERM)
        status, events = self.finish(process)
        self.assertEqual(status, 143)
        self.assertEqual(
            (events[-1]["event"], events[-1]["code"]), ("error", "cancelled")
        )
        self.assertEqual(self.read("stopped"), step + "\n")
        self.assertEqual(self.read("started"), "")

    def test_during_the_lookup(self):
        self.cancel_during("lookup")

    def test_during_the_check(self):
        self.cancel_during("dry")

    def test_during_the_download(self):
        self.cancel_during("download")
        self.assertFalse(
            os.path.exists(self.path("home/.local/state/deferred-apps/get/accepted"))
        )

    def test_after_the_download(self):
        self.cancel_during("root")

    def test_while_waiting_for_another_start(self):
        self.scenario["download"]["sleep"] = 60
        first = self.start("viewer", "--yes", "--events")
        self.wait_until(lambda: "download" in self.steps())
        second = self.start("viewer", "--yes", "--events")
        for line in second.stdout:
            if "Waiting" in line:
                break
        self.assertIsNone(first.poll())
        second.send_signal(signal.SIGTERM)
        status, events = self.finish(second)
        self.assertEqual(status, 143, events)
        self.assertIsNone(first.poll())

    def test_after_starting(self):
        # Long enough for this test on a busy machine
        process = self.start(
            "viewer", "--yes", "--events", FAKE_APP_RUNS="1", FAKE_GRACE="2"
        )
        for line in process.stdout:
            if json.loads(line)["event"] == "starting":
                break
        process.send_signal(signal.SIGTERM)
        self.wait_until(lambda: self.read("app-pid"))
        time.sleep(0.2)
        self.assertIsNone(process.poll())

    def test_last_moment_before_the_start(self):
        state = "home/.local/state/deferred-apps/get"
        lock = f"{state}/locks/viewer.lock"
        for flags in (["--events"], []):
            for number in (signal.SIGTERM, signal.SIGINT):
                with self.subTest(flags=flags, number=number):
                    self.forget_calls()
                    shutil.rmtree(self.path(state), ignore_errors=True)
                    process = self.start("viewer", "--yes", *flags, FAKE_SLOW_DISK="1")
                    self.wait_until(lambda: os.path.exists(self.path("noted")))
                    process.send_signal(number)
                    _, errors = process.communicate(timeout=WAIT)
                    self.assertEqual(process.returncode, 128 + number)
                    self.assertEqual("nothing was started" in errors, not flags)
                    self.assertEqual(self.read("started"), "")
                    self.assertEqual(self.read(lock), "")

    def test_at_any_moment(self):
        """Either nothing started, or the app runs and was not hit."""
        self.accept()
        began = time.monotonic()
        self.finish(self.start("viewer", "--events"))
        usual = time.monotonic() - began
        for number in range(40):
            self.forget_calls()
            process = self.start("viewer", "--events", FAKE_APP_RUNS="1")
            time.sleep(usual * number / 30)
            # What a careful caller does: hold it, look, then decide
            process.send_signal(signal.SIGSTOP)
            os.waitid(os.P_PID, process.pid, os.WSTOPPED | os.WEXITED | os.WNOWAIT)
            os.set_blocking(process.stdout.fileno(), False)
            try:
                started = b"starting" in os.read(process.stdout.fileno(), 65536)
            except BlockingIOError:
                started = False
            os.set_blocking(process.stdout.fileno(), True)
            if not started:
                process.send_signal(signal.SIGTERM)
            process.send_signal(signal.SIGCONT)
            if started:
                self.wait_until(lambda: self.read("started"))
                self.assertIsNone(process.poll())
            else:
                process.wait(WAIT)
                self.assertEqual(self.read("started"), "")
            self.end(process)

    def test_nobody_reads_the_events(self):
        self.scenario["download"]["before"] = [
            log(action="start", id=1, type=105, fields=[""])
        ]
        self.scenario["download"]["sleep"] = 60
        process = self.start("viewer", "--yes", "--events")
        self.wait_until(lambda: "download" in self.steps())
        time.sleep(0.1)  # the stand-in installs its handler
        process.stdout.close()
        process.wait(WAIT)
        self.assertEqual(self.read("started"), "")
        self.assertEqual(self.read("stopped"), "download\n")

    def test_nix_ends_with_a_killed_run(self):
        self.scenario["download"]["sleep"] = 60
        process = self.start("viewer", "--yes", "--events")
        self.wait_until(lambda: "download" in self.steps())
        time.sleep(0.1)
        process.kill()
        self.wait_until(lambda: self.read("stopped"))
        self.assertEqual(self.read("stopped"), "download\n")


class Consent(Case):
    def test_accepted_path(self):
        status, events = self.run_app("viewer", "--accept", self.outpath)
        self.assertEqual((status, events[-1]), (0, {"event": "starting"}))
        self.assertEqual(self.read("started"), "viewer 1\n")

    def test_another_path(self):
        for path in (self.outpath + "x", "", "/"):
            with self.subTest(path=path):
                status, events = self.run_app("viewer", "--accept", path)
                self.assertEqual((status, events[-1]["event"]), (10, "plan"))
        self.assertNotIn("download", self.steps())
        self.assertEqual(self.read("started"), "")

    def test_the_disk_space_is_part_of_the_plan(self):
        _, errors = self.start("viewer").communicate(timeout=WAIT)
        self.assertIn("Download: 2 MB, needs 9 MB on disk", errors)


class Twice(Case):
    def test_time_from_a_wrong_clock(self):
        self.accept()
        self.forget_calls()
        os.unlink(self.path("home/.local/state/deferred-apps/get/accepted/viewer.json"))
        lock = "home/.local/state/deferred-apps/get/locks/viewer.lock"
        self.write(lock, str(time.time_ns() + run.DAY * 10**9))
        self.accept()
        self.assertEqual(self.read("started"), "viewer 1\n")

    def test_two_starts(self):
        self.scenario["download"]["sleep"] = 1
        starts = [self.start("viewer", "--yes", "--events") for _ in range(4)]
        for process in starts:
            status, events = self.finish(process)
            self.assertEqual((status, events[-1]), (0, {"event": "starting"}))
        self.assertEqual(self.steps().count("download"), 1)
        self.assertEqual(self.read("started"), "viewer 1\n")

    def test_two_starts_with_files(self):
        self.scenario["download"]["sleep"] = 1
        files = ["/x/a", "/x/b"]
        starts = [
            self.start("viewer", "--yes", "--events", "--file", file) for file in files
        ]
        for process in starts:
            self.assertEqual(self.finish(process)[0], 0)
        self.assertEqual(self.steps().count("download"), 1)
        opened = self.read("arguments").split("\0")[:-1]
        self.assertEqual(sorted(opened), files)

    def test_second_takes_over_after_cancel(self):
        self.scenario["download"]["sleep"] = 1
        first = self.start("viewer", "--yes", "--events")
        self.wait_until(lambda: "download" in self.steps())
        time.sleep(0.1)
        second = self.start("viewer", "--yes", "--events")
        for line in second.stdout:
            if "Waiting" in line:
                break
        first.send_signal(signal.SIGTERM)
        self.assertEqual(self.finish(first)[0], 143)
        self.assertEqual(self.finish(second)[0], 0)
        self.assertEqual(self.read("started"), "viewer 1\n")

    def test_second_takes_over_if_the_first_loses_its_reader(self):
        self.scenario["download"]["sleep"] = 1
        first = self.start("viewer", "--yes", "--events", FAKE_SLOW_DISK="1")
        self.wait_until(lambda: "download" in self.steps())
        second = self.start("viewer", "--yes", "--events")
        for line in second.stdout:
            if "Waiting" in line:
                break
        self.wait_until(lambda: os.path.exists(self.path("noted")))
        first.stdout.close()
        self.assertEqual(first.wait(WAIT), 128 + signal.SIGPIPE)
        self.assertEqual(self.finish(second)[0], 0)
        self.assertEqual(self.read("started"), "viewer 1\n")

    def test_second_start_with_another_version(self):
        self.scenario["download"]["sleep"] = 1
        first = self.start("viewer", "--accept", self.outpath, "--events")
        self.wait_until(lambda: "download" in self.steps())
        self.new_nixpkgs("b")
        self.app(version="2")
        second = self.start("viewer", "--accept", self.outpath, "--events")
        self.assertEqual(self.finish(first)[0], 0)
        self.assertEqual(self.finish(second)[0], 0)
        self.assertEqual(self.read("started"), "viewer 1\nviewer 2\n")

    def test_lock_that_is_a_link(self):
        """An app could put it there, to a file that it cannot change itself."""
        self.write("precious", "text")
        locks = self.path("home/.local/state/deferred-apps/get/locks")
        os.makedirs(locks)
        os.symlink(self.path("precious"), f"{locks}/viewer.lock")
        self.assert_error("failed")
        self.assertEqual(self.read("precious"), "text")

    def test_new_file_that_is_a_link(self):
        self.write("precious", "text")
        path = self.path("state.json")
        for _ in range(2):
            os.symlink(self.path("precious"), f"{path}.{os.getpid()}.tmp")
            run.write_json(path, {"a": 1})
            self.assertEqual(run.read_json(path), {"a": 1})
            self.assertEqual(self.read("precious"), "text")
            self.assertFalse(os.path.islink(path))

    def test_the_lock_ends_with_the_start(self):
        self.start("viewer", "--yes", "--events", FAKE_APP_RUNS="1")
        self.wait_until(lambda: self.read("app-pid"))
        self.accept()
        self.assertEqual(self.read("started"), "viewer 1\n" * 2)


class Flatnix(Case):
    """On a computer that puts its apps in the sandbox of flatnix."""

    ACCEPTED = "safe/accepted/viewer.json"
    MANIFEST = "nix-support/flatnix-manifest.json"

    def setUp(self):
        super().setUp()
        os.mkdir(self.path("flatnix"))
        self.write("flatnix/apps.json", "{}")
        os.mkdir(self.path("system"))
        self.settings("a")
        # An app may be able to write to these
        os.mkdir(self.path("planted"))
        for tool in ("nix", "nix-store", "nix-instantiate", "flatnix"):
            self.write(
                f"planted/{tool}", '#!/bin/sh\n: >"$FAKE_BASE/planted-ran"', 0o755
            )
        self.environment["PATH"] = self.path("planted") + ":" + os.environ["PATH"]
        self.environment["NIX_CONFIG"] = "plugin-files = /home/x.so"

    def tearDown(self):
        self.assertFalse(os.path.exists(self.path("planted-ran")))
        for line in self.read("started").splitlines():
            self.assertIn(" in ", line, "an app has started without the sandbox")
        super().tearDown()

    def settings(self, letter):
        """Another configuration of flatnix is another path of its command."""
        os.makedirs(self.path("settings", letter), exist_ok=True)
        self.write(
            f"settings/{letter}/flatnix", f"#!{sys.executable} -I\n{FAKE_NIX}", 0o755
        )
        link = self.path("system/flatnix")
        if os.path.lexists(link):
            os.unlink(link)
        os.symlink(self.path("settings", letter, "flatnix"), link)
        self.wrapper = f"{self.store}/{letter * 32}-wrapper"

    def arguments(self, step):
        return next(arguments for name, arguments in self.calls() if name == step)

    def test_first_start(self):
        status, events = self.run_app("viewer", "--accept", self.outpath)
        self.assertEqual(status, 0, events)
        self.assertEqual(
            [e["event"] for e in events],
            ["lookup", "plan", "progress", "progress", "starting"],
        )
        self.assertEqual(
            events[1]["sandbox"], {"app_id": None, "tools_bytes": 0}, events[1]
        )
        self.assertEqual(events[3]["text"], "Preparing the sandbox")
        self.assertEqual(self.read("started"), "viewer 1 in org.flatnix.run.x\n")
        self.assertNotIn("--app-id", self.arguments("wrap"))
        roots = self.path("home/.local/state/deferred-apps/get/roots/viewer")
        self.assertEqual(os.readlink(roots), self.wrapper)

    def test_flatnix_wraps_what_was_accepted(self):
        self.accept()
        flake = self.arguments("wrap")[-1].removeprefix("path:")
        with open(flake + "/request.json") as file:
            request = json.load(file)
        self.assertEqual(
            request,
            {
                "attribute": "viewer",
                "narHash": "sha256-" + "A" * 43 + "=",
                "nixpkgs": self.source,
                "outpath": self.outpath,
                "program": "viewer",
                "system": "x86_64-linux",
            },
        )

    def test_known_app(self):
        self.write_json(
            "index.json", {"apps": {"viewer": entry("V", app_id="org.example.V")}}
        )
        self.accept()
        self.assertIn("--app-id org.example.V", " ".join(self.arguments("wrap")))
        self.assertEqual(self.read("started"), "viewer 1 in org.example.V\n")

    def test_other_permissions_need_a_new_question(self):
        """The next release of deferred-apps may know the ID of an app, or a better one."""
        self.accept()
        for app_id in ("org.example.V", "org.example.W", None):
            with self.subTest(app_id=app_id):
                self.write_json(
                    "index.json", {"apps": {"viewer": entry("V", app_id=app_id)}}
                )
                os.unlink(self.path("started"))
                shutil.rmtree(self.wrapper)
                status, events = self.run_app("viewer")
                self.assertEqual((status, events[-1]["event"]), (10, "plan"))
                self.assertEqual(events[-1]["sandbox"]["app_id"], app_id)
                self.assertEqual(self.read("started"), "")
                self.accept()
                started = f"viewer 1 in {app_id or 'org.flatnix.run.x'}\n"
                self.assertEqual(self.read("started"), started)

    def test_the_settings_of_the_user_are_not_used(self):
        names = ("CONF_DIR", "REMOTE", "STORE_DIR", "STATE_DIR", "CONFIG_HOME")
        self.environment |= {f"NIX_{name}": "/planted" for name in names}
        # Python itself would load what LD_PRELOAD names
        self.environment |= {"LD_BIND_NOW": "1", "https_proxy": "http://proxy"}
        self.accept()
        for step in ("lookup", "dry", "download", "add", "wrap", "references", "root"):
            environment = json.loads(self.read(f"environment-{step}"))
            # Python adds these to its own
            for name in ("LC_CTYPE", "PYTHONNOUSERSITE"):
                environment.pop(name, None)
            expected = {"FAKE_BASE", "HOME", "LC_ALL", "NIX_USER_CONF_FILES", "PATH"}
            proxies = {n for n in environment if n.endswith("_proxy")}
            self.assertEqual(set(environment) - proxies, expected)
            self.assertIn("https_proxy", proxies)
            self.assertEqual(environment["NIX_USER_CONF_FILES"], "/dev/null")
            self.assertNotIn("planted", environment["PATH"])
            # So its registry, its cache and the settings of git are out of reach
            self.assertTrue(environment["HOME"].startswith(self.path("safe/")))

    def test_the_home_directory_cannot_name_a_program(self):
        self.accept()
        good = json.loads(self.read(self.ACCEPTED))
        os.unlink(self.path("started"))
        # A package that looks like a wrapper. An app with access to the Nix daemon can
        # build one, and also code in a nixpkgs that the search evaluates.
        forged = f"{self.store}/{'g' * 32}-wrapper"
        shutil.copytree(self.wrapper, forged)
        self.write(
            f"{forged}/bin/viewer", "#!/bin/sh\n: >$FAKE_BASE/planted-ran", 0o755
        )
        self.write(f"{forged}-references", self.outpath + "\n")
        accepted = "home/.local/state/deferred-apps/get/accepted"
        self.write_json(f"{accepted}/viewer.json", good | {"wrapper": forged})
        self.assertEqual(self.run_app("viewer")[0], 0)
        self.assertEqual(self.read("started"), "viewer 1 in org.flatnix.run.x\n")
        os.unlink(self.path("started"))
        # The home directory can say that the user has accepted the app. That saves the
        # question after a restart, but flatnix builds the wrapper again.
        shutil.rmtree(self.path("safe"))
        self.forget_calls()
        self.assertEqual(self.run_app("viewer")[0], 0)
        self.assertIn("wrap", self.steps())
        self.assertEqual(self.read("started"), "viewer 1 in org.flatnix.run.x\n")
        os.unlink(self.path("started"))
        shutil.rmtree(self.path("safe"))
        self.assertEqual(self.run_app("viewer", "--accept", forged)[0], 10)
        for change in ({"app_id": "org.x.Y"}, {"outpath": forged}, {"wrapper": None}):
            self.write_json(f"{accepted}/viewer.json", good | change)
            self.assertEqual(self.run_app("viewer")[0], 10)
        self.assertEqual(self.read("started"), "")

    def registry(self, directory, letter):
        """A registry with another nixpkgs, as in ~/.config."""
        path = f"{self.store}/{letter * 32}-source"
        os.mkdir(path)
        self.write(f"{path}/default.nix", "")
        os.makedirs(self.path(directory, "nix"))
        entry = {
            "from": {"type": "indirect", "id": "nixpkgs"},
            "to": {"type": "path", "path": path},
        }
        self.write_json(f"{directory}/nix/registry.json", {"flakes": [entry]})
        return path

    def test_the_home_directory_cannot_name_a_nixpkgs(self):
        other = self.registry("home/.config", "g")
        self.accept()
        self.assertIn(self.source, self.arguments("lookup"))
        self.assertNotIn(other, self.read("calls"))

    def test_registry_of_home_manager(self):
        other = self.registry("config", "g")
        self.environment["FAKE_CONFIG"] = self.path("config")
        self.accept()
        self.assertIn(other, self.arguments("lookup"))
        environment = json.loads(self.read("environment-wrap"))
        self.assertEqual(environment["XDG_CONFIG_HOME"], self.path("config"))

    def test_no_safe_directory(self):
        # Another user, or an app through its group, could change it
        os.mkdir(self.path("safe"))
        os.chmod(self.path("safe"), 0o770)
        self.assertIn("no directory", self.assert_error("failed")[-1]["details"])
        os.mkdir(self.path("elsewhere"), 0o700)
        os.rmdir(self.path("safe"))
        os.symlink(self.path("elsewhere"), self.path("safe"))
        self.assert_error("failed")
        self.assertEqual(self.read("started"), "")

    def test_second_start(self):
        self.accept()
        self.forget_calls()
        status, events = self.run_app("viewer")
        self.assertEqual((status, events), (0, [{"event": "starting"}]))
        self.assertEqual(self.steps(), ["references"])
        self.assertEqual(self.read("started"), "viewer 1 in org.flatnix.run.x\n")

    def test_new_settings_and_new_nixpkgs_give_a_new_wrapper(self):
        self.accept()
        for change in (lambda: self.settings("b"), lambda: self.new_nixpkgs("b")):
            self.forget_calls()
            change()
            # The app is the same, so nobody is asked
            status, events = self.run_app("viewer")
            self.assertEqual((status, events[-1]), (0, {"event": "starting"}))
            self.assertIn("wrap", self.steps())
            self.assertEqual(
                json.loads(self.read(self.ACCEPTED))["wrapper"], self.wrapper
            )

    def test_offline_with_a_new_nixpkgs(self):
        self.accept()
        self.forget_calls()
        self.new_nixpkgs("b")
        self.app(version="2")
        self.scenario["dry"] = {"lines": [OFFLINE, REFUSED]}
        self.assertEqual(self.run_app("viewer")[0], 0)
        self.assertEqual(self.read("started"), "viewer 1 in org.flatnix.run.x\n")
        # The old wrapper has the old settings
        self.settings("b")
        os.unlink(self.path("started"))
        self.assert_error("offline")

    def test_downloads_are_turned_off(self):
        self.accept()
        self.settings("b")
        self.environment["DEFERRED_APPS_OFFLINE"] = "1"
        self.assertEqual(self.run_app("viewer")[0], 0)
        # flatnix builds a new wrapper, but only from what is here
        environment = json.loads(self.read("environment-wrap"))
        self.assertEqual(environment["NIX_CONFIG"], "substitute = false")

    def test_run_is_turned_off(self):
        self.scenario["probe"] = {
            "message": "flatnix run is off in this configuration; enable it with"
            " security.flatnix.imperativeRun.enable = true"
        }
        events = self.assert_error("flatnix")
        self.assertIn(
            "security.flatnix.imperativeRun.enable = true;", events[-1]["details"]
        )
        self.assertEqual(self.steps(), ["probe"])

    def test_old_flatnix(self):
        self.scenario["probe"] = {"message": "flatnix: unknown command run"}
        self.assertIn("too old", self.assert_error("flatnix")[-1]["message"])

    def test_the_command_is_missing(self):
        os.unlink(self.path("system/flatnix"))
        event = self.assert_error("flatnix")[-1]
        self.assertIn("missing", event["message"])
        self.assertIn("security.flatnix.enable = true;", event["details"])

    def test_home_manager(self):
        """Without the option, only a file in the home directory shows that flatnix is used."""
        os.unlink(self.path("flatnix/apps.json"))
        os.makedirs(self.path("home/.local/share/flatnix"))
        self.write("home/.local/share/flatnix/report.txt", "")
        events = self.assert_error("flatnix")
        self.assertIn("deferredApps.search.enable", events[-1]["details"])
        self.assertEqual(self.steps(), [])
        # With the option, that file does not matter
        self.environment["FAKE_FLATNIX"] = self.path("system/flatnix")
        os.unlink(self.path("home/.local/share/flatnix/report.txt"))
        self.accept()
        self.assertEqual(self.read("started"), "viewer 1 in org.flatnix.run.x\n")

    def test_flatnix_refuses(self):
        for message, code in (
            ("flatnix run: no manifest; not running it unsandboxed", "sandbox"),
            ("error: unable to download 'x': Could not resolve hostname", "offline"),
            ("error: writing to file: No space left on device", "disk"),
            ("error: something else", "failed"),
            ("flatnix run is off: imperativeRun.enable", "flatnix"),
        ):
            with self.subTest(message):
                self.scenario["wrap"] = {"lines": [message], "status": 1}
                self.assert_error(code)
        self.assertEqual(self.read(self.ACCEPTED), "")

    def test_flatnix_gives_a_path_without_a_sandbox(self):
        self.accept()
        good = f"{self.wrapper}/bin/viewer"
        os.unlink(self.path("started"))
        shutil.rmtree(self.path("safe"))
        for line in (
            f"{self.outpath}/bin/viewer",
            self.path("planted/nix"),
            f"{self.wrapper}/bin/../bin/viewer",
            f"{self.wrapper}/bin/other",
            f"{good} x",
            "",
        ):
            with self.subTest(line):
                self.scenario["wrap"] = {"lines": [line or " "]}
                self.assertIn(self.assert_error_code(), ("sandbox", "failed"))

    def assert_error_code(self):
        _, events = self.run_app("viewer", "--yes")
        self.assertEqual(events[-1]["event"], "error", events)
        self.assertEqual(self.read("started"), "")
        return events[-1]["code"]

    def test_damaged_wrappers(self):
        """Every start checks the wrapper, not only the first one."""
        group = {"appId": "org.flatnix.run.x", "bins": ["viewer"]}
        manifests = [
            {"decision": "passthrough", "reason": "excluded", "groups": [group]},
            {"decision": "wrapped", "groups": []},
            {"decision": "wrapped", "groups": [{**group, "passthrough": "x"}]},
            {"decision": "wrapped", "groups": [{**group, "appId": "org.other.App"}]},
            {"decision": "wrapped", "groups": [{**group, "appId": None}]},
            {"decision": "wrapped", "groups": [{**group, "bins": ["other"]}]},
            {"groups": [group]},
            [],
        ]
        self.accept()
        for manifest in manifests:
            with self.subTest(manifest=manifest):
                self.write_json(f"{self.wrapper}/{self.MANIFEST}", manifest)
                os.unlink(self.path("started"))
                # The stand-in of flatnix gives the same wrapper again
                self.assertEqual(self.assert_error_code(), "sandbox")
                self.write("started", "")
        self.write_json(
            f"{self.wrapper}/{self.MANIFEST}",
            {"decision": "wrapped", "groups": [group]},
        )
        self.assertEqual(self.run_app("viewer")[0], 0)

    def test_files_are_let_into_the_sandbox(self):
        """Only the command of flatnix in its own desktop entry does that."""
        self.accept()
        launcher = f"{self.store}/{'l' * 32}-flatnix-run"
        os.makedirs(f"{launcher}/bin")
        self.write(
            f"{launcher}/bin/flatnix-run",
            '#!/bin/sh\necho "launcher in x" >>"$FAKE_BASE/started"\n'
            'printf "%s\\0" "$@" >"$FAKE_BASE/arguments"\n',
            0o755,
        )
        self.write(f"{self.wrapper}-references", f"{self.outpath}\n{launcher}\n")
        group = {
            "appId": "org.flatnix.run.x",
            "bins": ["viewer"],
            "profile": "share/x.json",
            "desktopFiles": ["x.desktop"],
        }
        self.write_json(
            f"{self.wrapper}/{self.MANIFEST}",
            {"decision": "wrapped", "groups": [group]},
        )
        applications = f"{self.wrapper}/share/applications"
        os.makedirs(applications)
        run_viewer = f"{launcher}/bin/flatnix-run --profile {self.wrapper}/share/x.json"
        program = f"{self.outpath}/bin/viewer"
        right = f"{run_viewer} --file-forwarding -- {program} @@u %U @@"

        def opened(command, name="x"):
            for file in os.listdir(applications):
                os.unlink(f"{applications}/{file}")
            self.write(
                f"{applications}/{name}.desktop", f"[Desktop Entry]\nExec={command}\n"
            )
            self.write("arguments", "")
            self.assertEqual(self.run_app("viewer", "--file", "/x/a b")[0], 0)
            return self.read("arguments").split("\0")[:-1]

        self.assertEqual(
            opened(right),
            [*run_viewer.split()[1:], "--file-forwarding", "--", program]
            + ["@@u", "file:///x/a%20b", "@@"],
        )
        # An app that says nothing about files
        self.assertEqual(
            opened(right.replace(" @@u %U @@", ""))[-4:],
            [program, "@@", "/x/a b", "@@"],
        )
        # Anything else is not used. The program in the wrapper has the same sandbox.
        planted = self.path("planted")
        for command, name in (
            (right, "not-of-flatnix"),
            (f"{program} %U", "x"),
            (right.replace(launcher, planted), "x"),
            (right.replace(f"{self.wrapper}/share", planted), "x"),
            (right.replace(" --file-forwarding", ""), "x"),
            (right.replace(program, f"{self.outpath}/bin/other"), "x"),
            (right.replace(" -- ", " "), "x"),
        ):
            with self.subTest(command=command, name=name):
                self.assertEqual(opened(command, name), ["/x/a b"])

    def test_wrappers_that_lead_outside(self):
        self.accept()
        program = f"{self.wrapper}/bin/viewer"
        os.unlink(self.path("started"))
        os.unlink(program)
        self.assertEqual(self.assert_error_code(), "sandbox")
        os.symlink(f"{self.outpath}/bin/viewer", program)
        self.assertEqual(self.assert_error_code(), "sandbox")
        os.unlink(program)
        os.symlink("nothing", program)
        self.assertEqual(self.assert_error_code(), "sandbox")

    def test_wrapper_that_nix_has_not_built(self):
        """Anybody who gets a folder into the store can write a manifest into it."""
        self.accept()
        os.unlink(self.path("started"))
        for references in ("", f"{self.outpath}-other\n"):
            self.write(f"{self.wrapper}-references", references)
            self.assertEqual(self.assert_error_code(), "sandbox")

    def test_changed_state_file(self):
        self.accept()
        good = json.loads(self.read(self.ACCEPTED))
        fake = self.path("home/fake")
        shutil.copytree(self.wrapper, fake)
        self.write(
            f"{fake}/bin/viewer", f"#!/bin/sh\nexec {self.outpath}/bin/viewer", 0o755
        )
        for change in (
            {"wrapper": self.outpath},
            {"wrapper": fake},
            {"wrapper": f"{self.store}/../home/fake"},
            {"wrapper": None},
            {"program": "../../x/bin/viewer"},
            {"program": "other"},
            {"sandbox": "x"},
            {"sandbox": None, "wrapper": None},
        ):
            with self.subTest(change=change):
                self.forget_calls()
                self.write_json(self.ACCEPTED, good | change)
                status, events = self.run_app("viewer")
                if status == run.EXIT_NOT_ACCEPTED:
                    self.assertEqual(self.read("started"), "")
                else:
                    self.assertEqual((status, events[-1]), (0, {"event": "starting"}))
                    self.assertIn("wrap", self.steps())

    def test_flatnix_comes_and_goes(self):
        self.accept()
        self.forget_calls()
        os.unlink(self.path("flatnix/apps.json"))
        self.environment["PATH"] = self.path("bin") + ":" + os.environ["PATH"]
        # The question said that there is a sandbox
        status, events = self.run_app("viewer")
        self.assertEqual((status, events[-1]["sandbox"]), (10, None))
        self.assertEqual(self.read("started"), "")
        self.accept()
        self.assertEqual(self.read("started"), "viewer 1\n")
        os.unlink(self.path("started"))
        self.write("flatnix/apps.json", "{}")
        self.assertEqual(self.run_app("viewer")[0], 0)
        self.assertEqual(self.read("started"), "viewer 1 in org.flatnix.run.x\n")
        # Without an earlier start in the sandbox, there is a question
        shutil.rmtree(self.path("safe"))
        self.assertEqual(self.run_app("viewer")[0], 10)

    def test_nixpkgs_changes_after_the_question(self):
        trace = [
            "error:",
            '  22| throw "deferred-apps: this is not the accepted package"',
        ]
        end = "flatnix run: nix eval failed (exit status: 1)"
        self.scenario["wrap"] = {
            "lines": [*trace, "  error: some other error of imperativeRun", end],
            "status": 1,
        }
        self.assertIn(
            "could not be prepared", self.assert_error("failed")[-1]["message"]
        )
        self.forget_calls()
        self.assert_error("failed")
        self.assertNotIn("lookup", self.steps())
        error = "  error: deferred-apps: this is not the accepted package"
        self.scenario["wrap"]["lines"] = [*trace, error, end]
        self.assertIn("try again", self.assert_error("failed")[-1]["message"])
        self.forget_calls()
        self.run_app("viewer")
        self.assertIn("lookup", self.steps())

    def test_flake_that_somebody_has_changed(self):
        self.scenario["add"] = {"change": True}
        self.assert_error("failed")
        self.assertNotIn("wrap", self.steps())

    def test_nixpkgs_outside_of_the_store(self):
        self.environment["DEFERRED_APPS_NIXPKGS"] = self.path("nixpkgs")
        self.scenario["metadata"] = {"lines": [json.dumps({"path": self.source})]}
        self.accept()
        self.assertIn(f"path:{self.path('nixpkgs')}", self.arguments("metadata"))
        self.assertIn(self.source, self.arguments("hash"))

    def test_the_question_has_everything_that_flatnix_needs(self):
        manual = f"{self.store}/{HASH}-viewer-1-man"
        os.mkdir(manual)
        self.found |= {"paths": [self.outpath, manual], "fhs": True}
        self.scenario["lookup"] = {"lines": [json.dumps(self.found)]}
        status, events = self.run_app("viewer", "--yes")
        self.assertEqual(status, 0)
        self.assertEqual(events[1]["sandbox"]["tools_bytes"], sandbox.FHS_TOOLS)
        for step in ("dry", "download"):
            self.assertIn(manual, self.arguments(step))

    def test_unfree_app_with_several_outputs(self):
        self.app("vendor", unfree=True)
        self.found["outputs"] = ["out", "man"]
        self.scenario["lookup"] = {"lines": [json.dumps(self.found)]}
        self.assertEqual(self.run_app("vendor.app")[0], 10)
        self.assertIn(self.drv + "!out,man", self.arguments("dry"))

    def test_cancel_while_flatnix_builds(self):
        self.scenario["wrap"] = {"sleep": 60, "child": True}
        process = self.start("viewer", "--yes", "--events")
        self.wait_until(lambda: self.read("child"))
        process.send_signal(signal.SIGTERM)
        self.assertEqual(self.finish(process)[0], 143)
        self.assertEqual(self.read("started"), "")
        self.assertEqual(self.read("stopped"), "wrap\n")
        # The Nix that flatnix has started ends, too
        # Without a process that waits for it, it stays in the list with no command
        command = Path(f"/proc/{self.read('child')}/cmdline")
        self.wait_until(lambda: not command.exists() or not command.read_bytes())

    def test_two_starts(self):
        self.scenario["download"]["sleep"] = 1
        starts = [self.start("viewer", "--yes", "--events") for _ in range(2)]
        for process in starts:
            status, events = self.finish(process)
            self.assertEqual((status, events[-1]), (0, {"event": "starting"}))
        self.assertEqual(self.read("started"), "viewer 1 in org.flatnix.run.x\n")

    def test_ready(self):
        def ready():
            code = (
                DRIVER.replace("sys.exit(run.main(sys.argv[2:]))", "")
                + "print(sorted(run.ready_attributes()))"
            )
            return subprocess.run(
                [sys.executable, "-c", code, os.path.dirname(HERE)],
                env=self.environment,
                stdout=subprocess.PIPE,
                text=True,
                check=True,
            ).stdout.strip()

        self.assertEqual(ready(), "[]")
        self.accept()
        self.forget_calls()
        self.assertEqual(ready(), "['viewer']")
        self.assertEqual(self.steps(), [])
        self.settings("b")
        self.assertEqual(ready(), "[]")
        self.settings("a")
        shutil.rmtree(self.wrapper)
        self.assertEqual(ready(), "[]")

    def test_text_of_the_question(self):
        def text(app_id, tools=0):
            return run.sandbox_text(
                {"sandbox": {"app_id": app_id, "tools_bytes": tools}}
            )

        self.assertEqual(run.sandbox_text({"sandbox": None}), "")
        self.assertIn("permissions of org.gimp.GIMP on Flathub", text("org.gimp.GIMP"))
        self.assertIn("without internet, sound or access to your files", text(None))
        self.assertIn("another 20 MB of build tools", text(None, sandbox.FHS_TOOLS))


class References(unittest.TestCase):
    def setUp(self):
        # The computer that runs the tests may have flatnix
        no_flatnix = mock.patch.object(sandbox, "is_used", lambda: False)
        no_flatnix.start()
        self.addCleanup(no_flatnix.stop)

    def test_references(self):
        revision = "0123456789" * 4
        store = f"{run.STORE_DIR}/{HASH}-source"
        for ref, pinned, label in (
            (store, True, f"{HASH}-source"),
            (f"path:{store}?rev={revision}&narHash=sha256-a%2Bb", True, revision),
            (f"github:NixOS/nixpkgs/{revision}", True, revision),
            (f"github:NixOS/nixpkgs?rev={revision}", True, revision),
            ("github:NixOS/nixpkgs", False, "github:NixOS/nixpkgs"),
            ("/home/user/nixpkgs", False, "/home/user/nixpkgs"),
        ):
            with self.subTest(ref=ref):
                found = run.nixpkgs_from_ref(ref)
                self.assertEqual((found.pinned, found.label), (pinned, label))
                self.assertTrue(re.fullmatch(r"[0-9a-f]{32}", found.key))

    def test_registry(self):
        def entry(name, **to):
            return {"from": {"type": "indirect", "id": name}, "to": to}

        github = {"type": "github", "owner": "NixOS", "repo": "nixpkgs"}
        # "nix registry add nixpkgs/old" is only for that name
        branch = entry("nixpkgs", **github, rev="c" * 40)
        branch["from"]["ref"] = "old"
        named = entry("nixpkgs", type="indirect", id="unstable")
        for user, system, pinned, ref, label in (
            ([], [], False, "flake:nixpkgs", "flake:nixpkgs"),
            (None, [1, {}], False, "flake:nixpkgs", "flake:nixpkgs"),
            ([entry("nixpkgs", **github)],) * 2
            + (False, "flake:nixpkgs", "NixOS/nixpkgs"),
            (
                [entry("nixpkgs", **github, rev="a" * 40)],
                [entry("nixpkgs", **github, rev="b" * 40)],
                True,
                "flake:nixpkgs",
                "a" * 40,
            ),
            (
                [named],
                [entry("unstable", **github)],
                False,
                "flake:unstable",
                "NixOS/nixpkgs",
            ),
            (
                [branch],
                [entry("nixpkgs", **github, rev="b" * 40)],
                True,
                "flake:nixpkgs",
                "b" * 40,
            ),
            ([branch], [], False, "flake:nixpkgs", "flake:nixpkgs"),
            (
                # Nix follows this one itself, with the revision
                [entry("nixpkgs", type="indirect", id="unstable", rev="d" * 40)],
                [entry("unstable", **github)],
                True,
                "flake:nixpkgs",
                "d" * 40,
            ),
            (
                [named, entry("unstable", type="indirect", id="nixpkgs")],
                [],
                False,
                "flake:nixpkgs",
                "flake:nixpkgs",
            ),
        ):
            with self.subTest(user=user), tempfile.TemporaryDirectory() as base:
                os.mkdir(f"{base}/nix")
                for file, flakes in (("nix/registry", user), ("registry", system)):
                    with open(f"{base}/{file}.json", "w") as output:
                        json.dump({"version": 2, "flakes": flakes}, output)
                directories = {"XDG_CONFIG_HOME": base, "NIX_CONF_DIR": base}
                with mock.patch.dict(os.environ, directories):
                    found = run.nixpkgs_from_registry()
                self.assertEqual(
                    (found.pinned, found.ref, found.label), (pinned, ref, label)
                )


if __name__ == "__main__":
    unittest.main()
