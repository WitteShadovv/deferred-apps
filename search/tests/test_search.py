"""Tests for search.py and index.json.

    python3 -m unittest discover -s search/tests -p test_search.py

With DEFERRED_APPS_SEARCH_CHECK_NIXPKGS=/path/to/nixpkgs, every entry of the index is also
compared with that nixpkgs, and every free app must be on cache.nixos.org. This
evaluates all packages and asks the cache about each of them, but downloads none.
"""

import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

import run
import sandbox

import search

SCRIPT = os.path.join(os.path.dirname(HERE), "search.py")
ATTRIBUTE = re.compile(r"[A-Za-z_][A-Za-z0-9_'-]*(\.[A-Za-z_][A-Za-z0-9_'-]*)*")
RESULT_KEYS = {
    "attribute",
    "name",
    "generic",
    "description",
    "icon",
    "unfree",
    "size_upto",
    "state",
    "needs_module",
    "limited",
}
# meta.mainProgram is the command line tool, the index names the window
OTHER_PROGRAM = {"handbrake": "HandBrakeCLI", "mgba": "mgba"}


def first(words, ready=frozenset(), limit=5):
    return [r["attribute"] for r in search.search(words, limit, ready)]


class Index(unittest.TestCase):
    def test_entries(self):
        index = search.load_index()
        self.assertGreaterEqual(len(index), 50)
        for attribute, entry in index.items():
            with self.subTest(attribute):
                self.assertTrue(ATTRIBUTE.fullmatch(attribute))
                for key in ("name", "generic", "description", "program", "icon_name"):
                    self.assertIsInstance(entry[key], str)
                    self.assertTrue(entry[key])
                    self.assertTrue(entry[key].isprintable())
                    self.assertNotRegex(entry[key], r"^-|[<>\\\\]")
                self.assertRegex(entry["program"], r"^[A-Za-z0-9._+-]+$")
                self.assertRegex(entry["icon_name"], r"^[A-Za-z0-9._+-]+$")
                if entry["app_id"] is not None:
                    self.assertRegex(
                        entry["app_id"], r"^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+){2,}$"
                    )
                self.assertIsInstance(entry["unfree"], bool)
                if entry["unfree"]:
                    self.assertIsNone(entry["size_upto"])
                else:
                    # Without a size, no cache has it, and it can never be started
                    self.assertGreater(entry["size_upto"] or 0, 1_000_000)
                for key in ("keywords", "keywords_de", "categories"):
                    self.assertTrue(entry[key])
                    self.assertTrue(all(isinstance(w, str) and w for w in entry[key]))

    @unittest.skipUnless(
        os.environ.get("DEFERRED_APPS_SEARCH_CHECK_NIXPKGS"),
        "DEFERRED_APPS_SEARCH_CHECK_NIXPKGS is not set",
    )
    def test_nixpkgs(self):
        index = search.load_index()
        expression = """
          { path, names }:
          let
            pkgs = import path {
              system = "x86_64-linux";
              config = { allowUnfree = true; allowAliases = false; };
            };
            inherit (pkgs) lib;
          in
          map (
            name:
            let p = lib.attrByPath (lib.splitString "." name) null pkgs; in
            if p == null then null else {
              inherit (p.meta) unfree broken insecure;
              program = p.meta.mainProgram or null;
              out = builtins.unsafeDiscardStringContext (lib.getBin p).outPath;
            }
          ) (builtins.fromJSON names)
        """
        names = list(index)
        path = os.path.realpath(os.environ["DEFERRED_APPS_SEARCH_CHECK_NIXPKGS"])
        output = subprocess.run(
            [
                "nix-instantiate",
                "--eval",
                "--strict",
                "--json",
                "--readonly-mode",
                *run.LOOKUP_LIMITS,
                "-I",
                f"nixpkgs={path}",
                "-E",
                expression,
            ]
            + ["--arg", "path", path]
            + ["--argstr", "names", json.dumps(names)],
            check=True,
            stdout=subprocess.PIPE,
        ).stdout
        for name, real in zip(names, json.loads(output), strict=True):
            with self.subTest(name):
                self.assertIsNotNone(real, "not in nixpkgs")
                self.assertFalse(real["broken"] or real["insecure"])
                self.assertEqual(real["unfree"], index[name]["unfree"])
                if real["program"] is not None:
                    self.assertEqual(
                        real["program"], OTHER_PROGRAM.get(name, index[name]["program"])
                    )
        free = [
            r["out"]
            for n, r in zip(names, json.loads(output), strict=True)
            if not index[n]["unfree"]
        ]
        with tempfile.TemporaryDirectory() as empty:
            cache = subprocess.run(
                ["nix-store", "--store", empty, "--realise", "--dry-run", *free]
                + ["--option", "substituters", "https://cache.nixos.org"],
                check=True,
                capture_output=True,
                text=True,
            ).stderr
        self.assertIn("will be fetched", cache)
        self.assertNotIn("know how to build", cache)

    @unittest.skipUnless(
        os.environ.get("DEFERRED_APPS_SEARCH_ICONS"),
        "DEFERRED_APPS_SEARCH_ICONS is not set",
    )
    def test_icons(self):
        for attribute in search.load_index():
            self.assertIsNotNone(search.icon(attribute), attribute)


class Ranking(unittest.TestCase):
    def test_queries(self):
        with open(
            os.path.join(os.path.dirname(HERE), "queries.json"), encoding="utf-8"
        ) as file:
            queries = json.load(file)["queries"]
        # The measured hit rates. Raise them when the ranking gets better.
        splits = (("tuning", 37), ("held-out", 19), ("fresh", 35), ("trial", 22))
        for name, least in splits:
            with self.subTest(name):
                some = [q for q in queries if q["split"] == name]
                for query in some:
                    apps = {*query["any"], *query.get("not", [])}
                    self.assertLessEqual(apps, set(search.load_index()))
                    wrong = set(query.get("not", [])) & set(first(query["query"]))
                    self.assertFalse(wrong, query["query"])
                missed = [
                    q["query"]
                    for q in some
                    if not set(q["any"]) & set(first(q["query"]))
                ]
                self.assertGreaterEqual(
                    len(some) - len(missed), least, f"missed: {missed}"
                )

    def test_every_name_finds_its_app(self):
        for attribute, entry in search.load_index().items():
            with self.subTest(attribute):
                self.assertEqual(first(entry["name"])[0], attribute)

    def test_weak_matches_are_left_out(self):
        for words, wrong in (
            ("sign pdf", "signal-desktop"),
            ("virtual machine", "darktable"),
            ("photo editor", "vscodium"),
        ):
            self.assertNotIn(wrong, first(words, limit=100))
        # but the name of one app does not hide the similar ones
        self.assertIn("librewolf", first("firefox", limit=100))

    def test_unknown_words_do_not_change_the_others(self):
        # DB Browser for SQLite and Video Downloader came first
        self.assertEqual(first("zen browser"), first("browser"))
        self.assertEqual(first("kostenloser videoplayer"), first("videoplayer"))
        # Reaper is not a reader
        self.assertEqual(first("zzzz reader"), first("reader"))
        # but one known word of three is not enough
        self.assertEqual(first("qqqq zzzz browser"), [])

    def test_a_name_in_two_words(self):
        # "tube" alone is not in the index
        for words, attribute in {
            "free tube": "freetube",
            "libre wolf": "librewolf",
            "file zilla": "filezilla",
            "open ttd": "openttd",
        }.items():
            with self.subTest(words):
                self.assertEqual(first(words)[0], attribute)

    def test_every_attribute_finds_its_app(self):
        for attribute in search.load_index():
            with self.subTest(attribute):
                self.assertEqual(first(attribute)[0], attribute)

    def test_other_programs_of_the_same_vendor(self):
        for words, attribute in {
            "adobe photoshop": "gimp",
            "adobe illustrator": "inkscape",
            "adobe indesign": "scribus",
            "adobe premiere": "kdePackages.kdenlive",
            "adobe audition": "audacity",
            "adobe reader": "evince",
        }.items():
            with self.subTest(words):
                self.assertEqual(first(words)[0], attribute)

    def test_start_of_a_word(self):
        self.assertIn("strawberry", first("musikprogramm", limit=100))
        self.assertEqual(first("spotifyapp"), ["spotify"])
        self.assertEqual(first("zoomapp"), ["zoom-us"])
        self.assertEqual(first("signalapp")[0], "signal-desktop")
        self.assertEqual(first("signalmessenger")[0], "signal-desktop")
        self.assertEqual(first("kodiplayer"), ["kodi"])
        # A part of the name of Wire, or of a description, says nothing
        self.assertEqual(first("wireguard"), [])
        self.assertEqual(first("powershell"), [])

    def test_common_words(self):
        for words, attributes in {
            "zeichenprogramm": ["drawing", "krita"],
            "schreibprogramm": ["abiword", "libreoffice"],
            "vokabeltrainer": ["anki"],
            "pdf bearbeiten": ["pdfarranger"],
            "noten schreiben": ["musescore"],
            "dateien verschlüsseln": ["kdePackages.kleopatra", "veracrypt"],
            "private browser": ["tor-browser", "librewolf"],
            "sicherer browser": ["tor-browser", "librewolf"],
            "adobe reader": ["evince", "kdePackages.okular"],
            "7zip": ["kdePackages.ark", "file-roller"],
            "winrar": ["kdePackages.ark", "file-roller"],
            "skype": ["signal-desktop", "zoom-us"],
            "premiere": ["kdePackages.kdenlive", "shotcut"],
            "onenote": ["joplin-desktop", "xournalpp"],
            "itunes": ["rhythmbox", "strawberry"],
        }.items():
            with self.subTest(words):
                self.assertEqual(set(attributes) - set(first(words)), set())
                self.assertIn(first(words)[0], attributes)
        self.assertNotIn("audacity", first("pdf bearbeiten"))

    def test_prefix_typo_accent_case(self):
        self.assertEqual(first("spot")[0], "spotify")
        self.assertEqual(first("spotfiy")[0], "spotify")
        self.assertEqual(first("SPÓTIFY")[0], "spotify")
        self.assertEqual(first("libre office")[0], "libreoffice")

    def test_ready_first_among_similar(self):
        self.assertNotEqual(first("video editor")[0], "shotcut")
        self.assertEqual(first("video editor", {"shotcut"})[0], "shotcut")
        self.assertEqual(first("web browser", {"microsoft-edge"})[0], "microsoft-edge")
        # but not above a much better match
        self.assertEqual(first("firefox", {"chromium", "google-chrome"})[0], "firefox")
        self.assertEqual(first("spotify", {"strawberry", "vlc"})[0], "spotify")

    def test_nothing_found(self):
        self.assertEqual(first("qqqqzzzz"), [])
        self.assertEqual(first("qqqqzzzz", {"vlc"}), [])

    def test_empty_query_lists_ready_apps_first(self):
        for words in ("", "   ", "+++"):
            self.assertEqual(first(words, {"vlc"})[0], "vlc")
            self.assertEqual(len(first(words)), 5)

    def test_limit(self):
        self.assertEqual(len(search.search("video", 2, set())), 2)
        self.assertEqual(search.search("video", 0, set()), [])

    def test_odd_input(self):
        for words in (
            "$(id)",
            "a" * 100000,
            "video " * 5000,
            "\x00\n\udcff",
            "'; --",
            "🎬",
            "видео",
        ):
            self.assertIsInstance(first(words), list)


class Command(unittest.TestCase):
    def test_limited_in_the_sandbox(self):
        index = search.load_index()
        for used in (False, True):
            with mock.patch.object(sandbox, "is_used", lambda used=used: used):
                for attribute, entry in index.items():
                    limited = search.result(attribute)["limited"]
                    self.assertIs(limited, used and entry["app_id"] is None)

    def test_flatnix_is_reported(self):
        with tempfile.TemporaryDirectory() as data:
            done = self.run_search("--json", "vlc", XDG_DATA_HOME=data)
            with mock.patch.dict(os.environ, {"XDG_DATA_HOME": data}):
                blocked = "flatnix" if sandbox.is_blocked() else None
            self.assertEqual(json.loads(done.stdout)["blocked"], blocked)
            os.mkdir(os.path.join(data, "flatnix"))
            open(os.path.join(data, "flatnix", sandbox.USER_MARKER), "w").close()
            done = self.run_search("--json", "vlc", XDG_DATA_HOME=data)
            self.assertEqual(json.loads(done.stdout)["blocked"], "flatnix")
            self.assertIn("flatnix", self.run_search("vlc", XDG_DATA_HOME=data).stderr)

    def test_nothing_found_is_said(self):
        done = self.run_search("qqqqzzzz")
        self.assertEqual((done.returncode, done.stdout), (0, ""))
        self.assertIn("No app found", done.stderr)
        self.assertEqual(self.run_search("--json", "qqqqzzzz").stderr, "")

    def test_limit_of_zero(self):
        done = self.run_search("--limit", "0", "vlc")
        self.assertEqual((done.returncode, done.stdout, done.stderr), (0, "", ""))

    def test_usage(self):
        # The command works without --json
        self.assertIn("search [--json]", self.run_search("--help").stdout)

    def run_search(self, *arguments, **environment):
        with tempfile.TemporaryDirectory() as home:
            env = {
                "PATH": "",  # so nothing can call Nix
                "HOME": home,
                "XDG_STATE_HOME": home,
                "XDG_CACHE_HOME": home,
                "LC_ALL": "C",
                "PYTHONDONTWRITEBYTECODE": "1",
                **environment,
            }
            return subprocess.run(
                [sys.executable, SCRIPT, *arguments],
                check=False,
                env=env,
                capture_output=True,
                text=True,
            )

    def test_json(self):
        done = self.run_search("--json", "--limit", "3", "video", "editor")
        self.assertEqual(done.returncode, 0, done.stderr)
        answer = json.loads(done.stdout)
        self.assertEqual((answer["version"], answer["query"]), (1, "video editor"))
        self.assertEqual(len(answer["results"]), 3)
        for result in answer["results"]:
            self.assertEqual(set(result), RESULT_KEYS)
            self.assertEqual(result["state"], "new")
            self.assertIsNone(result["icon"])

    def test_icons(self):
        with tempfile.TemporaryDirectory() as icons:
            path = os.path.join(icons, "vlc.png")
            open(path, "w").close()
            done = self.run_search(
                "--json", "--limit=1", "vlc", DEFERRED_APPS_SEARCH_ICONS=icons
            )
            self.assertEqual(json.loads(done.stdout)["results"][0]["icon"], path)

    def test_words_like_options(self):
        self.assertEqual(self.run_search("--json", "-x").returncode, 0)
        done = self.run_search("--json", "--", "--limit", "vlc")
        self.assertEqual(json.loads(done.stdout)["query"], "--limit vlc")
        self.assertEqual(
            self.run_search("--json", "--limit", "many", "vlc").returncode, 2
        )

    def test_closed_output(self):
        program = os.path.join(os.path.dirname(HERE), "main.py")
        done = subprocess.run(
            ["sh", "-c", 'exec "$@" >&-', "sh", sys.executable, program]
            + ["search", "vlc"],
            check=False,
            stderr=subprocess.PIPE,
            text=True,
        )
        self.assertNotIn("Traceback", done.stderr)
        self.assertEqual(done.returncode, 0)

    def test_full_disk(self):
        program = os.path.join(os.path.dirname(HERE), "main.py")
        # The second one is larger than the buffer of Python
        for arguments in (["search", "vlc"], ["search", "--json", "--limit", "100"]):
            with open("/dev/full", "w") as full:
                done = subprocess.run(
                    [sys.executable, program, *arguments],
                    check=False,
                    stdout=full,
                    stderr=subprocess.PIPE,
                    text=True,
                )
            self.assertEqual(done.stderr, "deferred-apps: No space left on device\n")
            self.assertEqual(done.returncode, 1)

    def test_speed(self):
        def cpu():
            t = os.times()
            return t.children_user + t.children_system

        times = []
        for _ in range(5):
            start = cpu()
            self.run_search("--json", "video", "editor")
            times.append(cpu() - start)
        # Aim: 100 ms on an idle machine. CPU time, because a busy machine
        # changes it less than the time on the clock. It can still double.
        self.assertLess(min(times), 0.5)


if __name__ == "__main__":
    unittest.main()
