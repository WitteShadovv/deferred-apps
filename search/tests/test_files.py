"""Tests for the way from a file to an app: file-types.py, search.for_file and the window.

test_run.py has the tests of what the app gets.
"""

import importlib.util
import os
import subprocess
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(HERE), str(HERE / "tests")]

import open as opener
import test_open
import test_run
from test_open import OUTPATH, PLAN, needs_window

import search

specification = importlib.util.spec_from_file_location(
    "file_types", HERE / "file-types.py"
)
file_types = importlib.util.module_from_spec(specification)
specification.loader.exec_module(file_types)

SHEET = "application/vnd.oasis.opendocument.spreadsheet"
PARENTS = file_types.parents_of(
    [
        # From the database of shared-mime-info 2.5.1
        "image/x-canon-cr2 image/x-dcraw\n",
        "image/x-canon-cr2 image/tiff\n",
        "image/x-canon-cr3 image/x-dcraw\n",
        "audio/x-ms-wma application/vnd.ms-asf\n",
        "audio/webm video/webm\n",
        f"{SHEET} application/zip\n",
        "image/svg+xml application/xml\n",
        "application/xml text/plain\n",
        "text/x-shellscript application/x-executable\n",
        "a/circle a/round\n",
        "a/round a/circle\n",
    ]
)


def known(program, *kinds):
    return {
        "Desktop Entry": {
            "Exec": f"{program} %U",
            "MimeType": "".join(f"{k};" for k in kinds),
        }
    }


class FileTypes(unittest.TestCase):
    def test_apps_by_type(self):
        index = {
            "office": {"program": "office"},
            "kdePackages.photo": {"program": "photo"},
            "other": {"program": "window"},
            "nothing": {"program": "nothing"},
        }
        entries = {
            "office": [
                known("office", "a/old"),
                known("office", SHEET),
                known("x", "a/x"),
            ],
            "photo": [known("/bin/Photo", "image/png", "inode/directory", "")],
            "other": [known("window-3", "image/png", "application/octet-stream")],
        }
        types = [
            "a/New",
            SHEET,
            "image/png",
            "inode/directory",
            "application/octet-stream",
        ]
        names = file_types.names_of(types, ["a/old a/New\n"])
        self.assertEqual(
            file_types.apps_by_type(index, entries, names),
            {
                "a/New": ["office"],
                SHEET: ["office"],
                "image/png": ["kdePackages.photo", "other"],
            },
        )

    def test_entry_takes_nothing_from_installed_apps(self):
        for kind, expected in (
            # An app that only names TIFF opens it today
            ("image/x-canon-cr2", ["image/tiff"]),
            # Nothing is left that an app for raw photos would not lose
            ("image/x-canon-cr3", []),
            ("audio/x-ms-wma", ["application/vnd.ms-asf"]),
            ("audio/webm", ["video/webm"]),
            # But an archive manager is not the app for a spreadsheet
            (SHEET, [SHEET]),
            ("application/zip", ["application/zip"]),
            ("image/svg+xml", []),
            ("text/csv", []),
            ("application/x-executable", []),
            ("a/circle", []),
        ):
            with self.subTest(kind):
                self.assertEqual(file_types.entry_types([kind], PARENTS), expected)


class ForFile(unittest.TestCase):
    def setUp(self):
        def app(installs, *categories, **more):
            entry = test_run.entry("X", installs=installs, categories=list(categories))
            return {**entry, **more}

        index = {
            "browser": app(900, "WebBrowser", "Viewer"),
            "editor": app(500, "Graphics"),
            "viewer": app(10, "Viewer"),
            "vendor": app(800, "Viewer", unfree=True),
            "archiver": app(300, "Archiving"),
        }
        types = {
            "image/png": ["browser", "editor", "vendor", "viewer", "gone"],
            "application/zip": ["archiver"],
        }
        for name, value in (("_index", index), ("_types", types)):
            change = mock.patch.object(search, name, value)
            change.start()
            self.addCleanup(change.stop)

    def attributes(self, kinds, ready=frozenset()):
        return [app["attribute"] for app in search.for_file(kinds, ready)]

    def test_order(self):
        png = ["image/png", "application/zip"]
        self.assertEqual(
            self.attributes(png), ["viewer", "editor", "vendor", "browser"]
        )
        self.assertEqual(self.attributes(png, {"browser"})[0], "browser")

    def test_more_general_type(self):
        self.assertEqual(
            self.attributes(["application/x-new", "application/zip"]), ["archiver"]
        )
        self.assertEqual(self.attributes(["application/x-new"]), [])
        self.assertEqual(self.attributes([]), [])


@unittest.skipUnless(os.path.exists(search.TYPES), "file-types.py has not run")
class RealTypes(unittest.TestCase):
    def test_usual_files(self):
        for kind, expected in (
            (SHEET, "libreoffice"),
            ("application/pdf", "evince"),
            ("image/png", "loupe"),
            ("video/mp4", "vlc"),
            ("application/epub+zip", "foliate"),
            ("application/x-blender", "blender"),
            ("application/x-krita", "krita"),
            ("application/zip", "file-roller"),
        ):
            with self.subTest(kind):
                found = [app["attribute"] for app in search.for_file([kind])]
                self.assertIn(expected, found[:3])


@needs_window
class OpenFiles(test_open.Case):
    def setUp(self):
        super().setUp()
        types = {
            SHEET: ["kdePackages.kdenlive"],
            "image/png": ["gimp", "kdePackages.kdenlive"],
            "application/zip": ["gimp"],
        }
        change = mock.patch.object(search, "_types", types)
        change.start()
        self.addCleanup(change.stop)
        self.program("run", PLAN, {"exit": 10})
        self.program("run-yes", PLAN, {"event": "starting"})

    def file(self, name, data=b"x"):  # an empty file has a type of its own
        path = self.fake / name
        path.write_bytes(data)
        return str(path)

    def open(self, *texts):
        with mock.patch("sys.stderr"):
            return opener.open_files(texts)

    def test_from_the_file_to_the_app(self):
        file = self.file("My <b> plan.ods", b"x")
        self.answers(list="enter")
        self.assertEqual(self.open(file), 0)
        self.assertIn("Apps That Open “My <b> plan.ods”", self.texts("list"))
        self.assertNotIn("GIMP", self.texts("list"))
        app = "kdePackages.kdenlive"
        self.assertEqual(
            self.lines("runs"),
            [[app, "--file", file], [app, "--accept", OUTPATH, "--file", file]],
        )

    def test_the_content_counts(self):
        file = self.file("picture", b"\x89PNG\r\n\x1a\n" + bytes(20))
        self.answers(list="close")
        self.assertEqual(self.open("file://" + file), 130)
        self.assertIn("GIMP", self.texts("list"))

    def test_several_files(self):
        one, two = self.file("a.ods"), self.file("b c.ods")
        self.file("c.png", b"\x89PNG\r\n\x1a\n")
        self.answers(list="enter", question="close")
        self.assertEqual(
            self.open(one, str(self.fake / "c.png"), two, "/gone.ods"), 130
        )
        self.assertIn("Apps That Open These 2 Files", self.texts("list"))
        self.assertEqual(self.lines("runs")[0][1:], ["--file", one, "--file", two])

    def test_a_thousand_files(self):
        """The window would come seconds later if each file was compared to all types."""
        looked = []

        class Types(dict):
            def __iter__(self):
                looked.append(1)
                return super().__iter__()

        search._types = Types(search._types)
        files = [self.file(f"{number}.ods") for number in range(1000)]
        kinds = opener.load_window().file_kinds(files)
        self.assertEqual(set(kinds), set(files))
        self.assertEqual(set(map(tuple, kinds.values())), {(SHEET, "application/zip")})
        self.assertEqual(len(looked), 1)

    def test_another_app_by_name(self):
        file = self.file("a.ods")
        self.answers(list="type gimp then enter", question="close")
        self.assertEqual(self.open(file), 130)
        self.assertEqual(self.lines("runs"), [["gimp", "--file", file]])

    def test_no_app(self):
        file = self.file("a.unheard-of", b"\x00\x01")
        self.answers(list="enter then close")
        self.assertEqual(self.open(file), 130)
        self.assertIn("No App Found for This File", self.texts("list"))
        self.assertEqual(self.lines("runs"), [])

    def test_files_that_are_gone(self):
        self.answers(list="close")
        self.assertEqual(self.open("/gone.ods"), 1)
        self.assertIn("GIMP", self.texts("list"))

    def test_names_from_elsewhere(self):
        for text, path in (
            ("file:///a%20b%25", "/a b%"),
            ("file://localhost/a", "/a"),
            ("file:///%FF", os.fsdecode(b"/\xff")),
            ("/a%20b", "/a%20b"),
            ("-a", os.path.abspath("-a")),
        ):
            with self.subTest(text):
                self.assertEqual(opener.local_path(text), path)

    def test_command(self):
        for arguments in (["open", "--file"], ["open", "--file", "/gone"]):
            environment = {k: v for k, v in os.environ.items() if k != "DISPLAY"}
            environment.pop("WAYLAND_DISPLAY", None)
            done = subprocess.run(
                [sys.executable, str(HERE / "main.py"), *arguments],
                check=False,
                capture_output=True,
                text=True,
                env=environment,
            )
            self.assertEqual(done.returncode, 1)
            self.assertIn("deferred-apps search", done.stderr)


if __name__ == "__main__":
    unittest.main()
