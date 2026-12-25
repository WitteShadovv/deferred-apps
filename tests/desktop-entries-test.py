"""Tests of scripts/update-desktop-entries.py, without a network.

desktop-entries-test.py SCRIPT LIST
"""

import importlib.util
import io
import json
import pathlib
import re
import subprocess
import sys
import tempfile
import unittest

from compression import zstd

spec = importlib.util.spec_from_file_location("script", sys.argv[1])
script = importlib.util.module_from_spec(spec)
spec.loader.exec_module(script)

STORE = f"/nix/store/{'0' * 32}"


def entry(*lines):
    return "\n".join(["[Desktop Entry]", "Type=Application", *lines]) + "\n"


class ParseTest(unittest.TestCase):
    def test_keeps_what_a_launcher_uses(self):
        text = "# comment\n\n" + entry(
            "Name=Paint",
            "Name[de]=Malen",
            "MimeType=image/png;",
            "Exec=paint --new %F",
            "Terminal=false",
            "X-Something=1",
            "Actions=blank;missing;",
        )
        text += "\n[Desktop Action blank]\nName=Blank\nExec=paint --blank\nIcon=x\n"
        self.assertEqual(
            script.parse(text),
            {
                "Desktop Entry": {
                    "Name": "Paint",
                    "MimeType": "image/png;",
                    "Exec": "paint --new %F",
                    "Actions": "blank;missing;",
                },
                "Desktop Action blank": {"Name": "Blank", "Exec": "paint --blank"},
            },
        )

    def test_nothing_of_one_build(self):
        cases = {
            f"{STORE}-vlc-3/bin/vlc --started-from-file %U": "vlc --started-from-file %U",
            f'"{STORE}-vlc-3/bin/vlc" %U': "vlc %U",
            f"app --data {STORE}-data-1/share %f": "app %f",
            f"app --data {STORE}-data-1/share": "app",
            f"app --url=%u --data {STORE}-data-1/share": "app",
            "env A=1 B= app --new %F": "app --new %F",
            f"/usr/bin/env A=1 {STORE}-app-1/bin/app %F": "app %F",
            'sh -c "app >/dev/null 2>&1"': "app",
            "app %u --x %U": "app %u --x",
        }
        for line, expected in cases.items():
            with self.subTest(line):
                found = script.parse(
                    entry("Name=X", f"Exec={line}", f"Icon={STORE}/x.png")
                )
                self.assertEqual(
                    found, {"Desktop Entry": {"Name": "X", "Exec": expected}}
                )

    def test_entries_that_no_menu_shows(self):
        for lines in (
            ["Name=X", "Exec=x", "NoDisplay=true"],
            ["Name=X", "Exec=x", "Hidden=true"],
            ["Name=X"],
            ["Exec=x"],
            ["Name=X", "Exec=$(touch x)"],
            ["Name=X", 'Exec="Two Words" %u'],
        ):
            with self.subTest(lines):
                self.assertIsNone(script.parse(entry(*lines)))
        self.assertIsNone(script.parse("[Desktop Entry]\nType=Link\nName=X\nExec=x\n"))
        self.assertIsNone(script.parse("no entry"))

    def test_control_characters_are_left_out(self):
        found = script.parse(entry("Name=X", "Comment=a\x1b[31mb", "Exec=x"))
        self.assertEqual(found, {"Desktop Entry": {"Name": "X", "Exec": "x"}})

    def test_categories_that_would_stop_a_build(self):
        cases = {
            "Audio;AudioEditing;X-Jack": "Audio;X-Jack;",
            "TrayIcon;Utility;": "Utility;",
            "Graphics,2DGraphics;": None,
        }
        for value, expected in cases.items():
            with self.subTest(value):
                found = script.parse(entry("Name=X", "Exec=x", f"Categories={value}"))
                self.assertEqual(found["Desktop Entry"].get("Categories"), expected)

    def test_variants_without_the_app_itself(self):
        def names(*lines):
            files = {
                f"{number}.desktop": entry(f"Name={number}", f"Exec={line}")
                for number, line in enumerate(lines)
            }
            return [e["Desktop Entry"]["Name"] for e in script.visible(files)]

        self.assertEqual(names("synth -O oss", "synth -O jack", "other"), ["2"])
        self.assertEqual(names("synth -O oss", "synth %f"), ["1", "0"])
        self.assertEqual(names("synth -O oss"), ["0"])

    def test_the_app_itself_comes_first(self):
        files = {
            "org.example.App.Settings.desktop": entry("Name=Settings", "Exec=app -s"),
            "app-hidden.desktop": entry("Name=H", "Exec=app", "NoDisplay=true"),
            "org.example.App.desktop": entry("Name=App", "Exec=app %U"),
        }
        names = [e["Desktop Entry"]["Name"] for e in script.visible(files)]
        self.assertEqual(names, ["App", "Settings"])


class NamesTest(unittest.TestCase):
    def test_names(self):
        def line(attr, name, file="x"):
            path = f"{STORE}-{name}/share/applications/{file}.desktop"
            return f"{attr}.out   1,234 r {path}"

        listing = "\n".join(
            [
                line("calc", "calc-1.0"),
                line("kdePackages.edit", "edit-26.8"),
                line("game-unwrapped", "game-unwrapped-3"),
                line("some-attr", "Real-Name-3"),
                line("setA.same", "same-1"),
                line("setB.same", "same-1"),
                line("empty", "empty-1"),
                f"({line('dependency', 'dependency-1')})",
                "deep.out 1 r " + f"{STORE}-deep-1/lib/share/applications/x.desktop",
            ]
        )
        found = script.packages(listing)
        self.assertNotIn("dependency", found)
        self.assertNotIn("deep", found)
        entries = {attr: [attr] for attr in found} | {"empty": []}
        self.assertEqual(
            script.by_name(found, entries),
            {
                "Real-Name": ["some-attr"],
                "calc": ["calc"],
                "edit": ["kdePackages.edit"],
                "game": ["game-unwrapped"],
                "game-unwrapped": ["game-unwrapped"],
                "some-attr": ["some-attr"],
            },
        )
        # In nixpkgs, `edit` can be another app
        chosen = script.by_name(found, entries, {"edit", "calc"})
        self.assertNotIn("edit", chosen)
        self.assertEqual(chosen["kdePackages.edit"], ["kdePackages.edit"])
        self.assertIn("calc", chosen)


class CacheTest(unittest.TestCase):
    """The binary cache, played by a dictionary."""

    def cache(self, answers):
        class Fake(script.Cache):
            def get(self, path):
                return io.BytesIO(answers[path])

        return Fake()

    def package(self, digest, files, links=None, frames=1, pack=bytes):
        """The answers of the cache for one package."""
        archive, nodes = b"start", {}
        for name, text in files.items():
            nodes[name] = {
                "type": "regular",
                "size": len(text),
                "narOffset": len(archive),
            }
            archive += text + b"between"
        for name, target in (links or {}).items():
            nodes[name] = {"type": "symlink", "target": target}
        archive += b"end" * 50_000
        root = {"entries": {"share": {"entries": {"applications": {"entries": nodes}}}}}
        half = len(archive) // frames + 1
        parts = [archive[i : i + half] for i in range(0, len(archive), half)]
        packed = b"".join(map(zstd.compress, parts))
        info = f"URL: nar/{digest}\nCompression: zstd\nFileSize: {len(packed)}\n"
        return {
            f"{digest}.narinfo": info.encode(),
            f"{digest}.ls": pack(json.dumps({"root": root}).encode()),
            f"nar/{digest}": packed,
        }

    def test_files_and_links(self):
        a, b = "a" * 32, "b" * 32
        directory = "share/applications"
        answers = self.package(
            a, {"x.desktop": b"one"}, {"y.desktop": f"/nix/store/{b}-b/{directory}/z"}
        )
        for frames in (1, 3):
            with self.subTest(frames):
                answers |= self.package(
                    b, {"q": b"no", "z": b"two" * 999}, None, frames
                )
                found = self.cache(answers).read(
                    f"/nix/store/{a}-a", {f"{directory}/{n}.desktop" for n in "xy"}, 1e6
                )
                self.assertEqual(
                    found,
                    {
                        f"{directory}/x.desktop": "one",
                        f"{directory}/y.desktop": "two" * 999,
                    },
                )

    def test_compressed_listing(self):
        digest = "a" * 32
        file = "share/applications/x.desktop"
        answers = self.package(digest, {"x.desktop": b"one"}, pack=zstd.compress)
        found = self.cache(answers).read(f"/nix/store/{digest}-a", {file}, 1e6)
        self.assertEqual(found, {file: "one"})

    def test_large_packages(self):
        listing = "\n".join(
            f"{attr}.out 1 r /nix/store/{digest * 32}-{attr}-1/share/applications/x.desktop"
            for attr, digest in (("known-unwrapped", "a"), ("other", "b"))
        )
        text = entry("Name=X", "Exec=x").encode()
        answers = {}
        for digest in "ab":
            answers |= self.package(digest * 32, {"x.desktop": text})
        entries, skipped, failed = script.read_all(
            script.packages(listing), self.cache(answers), 10, {"known"}
        )
        self.assertEqual(
            entries,
            {"known-unwrapped": [{"Desktop Entry": {"Name": "X", "Exec": "x"}}]},
        )
        self.assertEqual((skipped, failed), ({"other"}, {}))

    def test_link_in_a_circle(self):
        digest = "a" * 32
        file = "share/applications/x.desktop"
        path = f"/nix/store/{digest}-a"
        answers = self.package(digest, {}, {"x.desktop": f"{path}/{file}"})
        self.assertEqual(self.cache(answers).read(path, {file}, 1e6), {})


class ListTest(unittest.TestCase):
    def test_list(self):
        with open(LIST, encoding="utf-8") as file:
            text = file.read()
        known = json.loads(text)
        self.assertGreaterEqual(len(known), script.MINIMUM)
        self.assertEqual(list(known), sorted(known))
        self.assertNotIn("/nix/store/", text)
        for name, entries in known.items():
            self.assertTrue(entries, name)
            for entry in entries:
                self.assertLessEqual(set(entry["Desktop Entry"]), set(script.KEYS))
                self.assertTrue(entry["Desktop Entry"]["Name"])
                self.assertTrue(re.match(r"[\w.+-]+", entry["Desktop Entry"]["Exec"]))

    def test_every_entry_is_valid(self):
        """The build of a launcher stops if its entry is not."""
        with open(LIST, encoding="utf-8") as file:
            known = json.load(file)
        with tempfile.TemporaryDirectory() as directory:
            for name, entries in known.items():
                for number, sections in enumerate(entries):
                    main = {"Type": "Application"} | sections["Desktop Entry"]
                    # Launchers leave out actions without a section
                    actions = [
                        action
                        for action in main.pop("Actions", "").split(";")
                        if f"Desktop Action {action}" in sections
                    ]
                    if actions:
                        main["Actions"] = "".join(f"{action};" for action in actions)
                    lines = []
                    for title, values in (sections | {"Desktop Entry": main}).items():
                        lines.append(f"[{title}]")
                        lines += [f"{key}={value}" for key, value in values.items()]
                    path = pathlib.Path(directory, f"{name}-{number}.desktop")
                    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
            files = sorted(map(str, pathlib.Path(directory).iterdir()))
            result = subprocess.run(
                ["desktop-file-validate", "--no-hints", "--no-warn-deprecated", *files],
                capture_output=True,
                text=True,
                check=False,
            )
        self.assertEqual(result.returncode, 0, result.stdout[-3000:] + result.stderr)


if __name__ == "__main__":
    LIST = sys.argv.pop()
    sys.argv.pop()
    unittest.main()
