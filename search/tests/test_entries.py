"""Tests for entries.py: commands of desktop entries with files."""

import os
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

import entries


class Commands(unittest.TestCase):
    def test_codes(self):
        a, b = "/home/x/a b.ods", "/home/x/ü%41;$(id).ods"
        uris = [
            "file:///home/x/a%20b.ods",
            "file:///home/x/%C3%BC%2541%3B%24%28id%29.ods",
        ]
        for words, expected in (
            (["app", "%F"], [["app", a, b]]),
            (["app", "%U"], [["app", *uris]]),
            (["app", "-x", "%f"], [["app", "-x", a], ["app", "-x", b]]),
            (
                ["app", "%u", "--end"],
                [["app", uris[0], "--end"], ["app", uris[1], "--end"]],
            ),
            (["app", "--file=%f"], [["app", f"--file={a}"], ["app", f"--file={b}"]]),
            # Without a code
            (["app", "--new"], [["app", "--new", a, b]]),
            # The sandbox of flatnix
            (
                ["run", "--", "app", "@@u", "%U", "@@"],
                [["run", "--", "app", "@@u", *uris, "@@"]],
            ),
            (["app", "%i", "%k", "100%%", "", "%F"], [["app", "100%", "", a, b]]),
        ):
            with self.subTest(words):
                self.assertEqual(entries.with_files(words, [a, b]), expected)

    def test_names_that_are_not_text(self):
        name = os.fsdecode(b"/x/\xff.ods")
        self.assertEqual(
            entries.with_files(["app", "%U"], [name]), [["app", "file:///x/%FF.ods"]]
        )
        self.assertEqual(entries.with_files(["app", "%F"], [name]), [["app", name]])


class Entries(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = directory.name

    def write(self, name, *lines):
        with open(os.path.join(self.directory, name), "w") as file:
            file.write("\n".join(lines) + "\n")

    def test_read(self):
        self.write(
            "a.desktop",
            "# x",
            "[Desktop Entry]",
            'Exec=env A=b "my app" %U',
            "[Desktop Action x]",
            "Exec=other",
        )
        self.write("b.desktop", "Exec=before the group")
        self.write("c.desktop", "[Desktop Entry]", 'Exec="not closed')
        self.write("d.txt", "[Desktop Entry]", "Exec=app")
        with open(os.path.join(self.directory, "e.desktop"), "wb") as file:
            file.write(b"[Desktop Entry]\nExec=\xff\n")
        os.mkdir(os.path.join(self.directory, "f.desktop"))
        self.assertEqual(
            list(entries.read(self.directory)),
            [
                (
                    "a.desktop",
                    {"Exec": 'env A=b "my app" %U'},
                    ["env", "A=b", "my app", "%U"],
                )
            ],
        )
        self.assertEqual(list(entries.read("/nonexistent")), [])

    def test_title(self):
        """The file must not become the title of the window."""
        self.write(
            "a.desktop", "[Desktop Entry]", "Name=100% Mail", "Exec=app -t %c %u"
        )
        self.write("b.desktop", "[Desktop Entry]", "Exec=app -t %c %u")
        self.assertEqual(
            [
                entries.with_files(words, ["/x"])
                for _, _, words in entries.read(self.directory)
            ],
            [
                [["app", "-t", "100% Mail", "file:///x"]],
                [["app", "-t", "", "file:///x"]],
            ],
        )

    def test_best(self):
        kinds = {"MimeType": "a/b;"}
        plain, writer = ["office", "%U"], ["office", "--writer", "%U"]
        hidden = {**kinds, "NoDisplay": "true"}
        for found, expected in (
            ([], None),
            ([("a", kinds, ["office"])], None),
            ([("a", kinds, writer), ("b", kinds, plain)], plain),
            ([("a", {}, plain), ("b", kinds, writer)], writer),
            ([("a", hidden, plain), ("b", kinds, writer)], writer),
            # Only for links
            (
                [
                    ("a", {"MimeType": "x-scheme-handler/x;"}, plain),
                    ("b", hidden, writer),
                ],
                writer,
            ),
        ):
            with self.subTest(found):
                self.assertEqual(entries.best(found), expected)


if __name__ == "__main__":
    unittest.main()
