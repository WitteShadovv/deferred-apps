"""Unit tests of lib/flatnix-check.py. Usage: flatnix-check-test.py <flatnix-check.py>"""

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest

SCRIPT = sys.argv.pop(1)
spec = importlib.util.spec_from_file_location("flatnix_check", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

RUN = "/nix/store/x-flatnix-run/bin/flatnix-run"
APP = "org.example.App"


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = os.path.realpath(self.enterContext(tempfile.TemporaryDirectory()))
        self.app = os.path.join(self.tmp, "app")
        self.out = os.path.join(self.tmp, "wrapper")
        self.write(self.app, "bin/app", "the real program, no sandbox")
        self.write(self.out, "bin/app", "flatnix script")
        self.profile = f"{self.out}/share/flatnix/{APP}.profile.json"
        self.group = {
            "appId": APP,
            "bins": ["app"],
            "profile": f"share/flatnix/{APP}.profile.json",
            "desktopFiles": [],
        }
        self.manifest = {"decision": "wrapped", "reason": None, "groups": [self.group]}

    def write(self, root, rel, text):
        path = os.path.join(root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)

    def desktop(self, name, command, extra="", exec_line=None):
        line = (
            exec_line
            or f"{RUN} --profile {self.profile} --file-forwarding -- {command}"
        )
        self.write(
            self.out,
            f"share/applications/{name}",
            f"[Desktop Entry]\nName=The App\nExec={line}\n{extra}\n"
            "[Desktop Action x]\nExec=/bin/false\n",
        )
        self.group["desktopFiles"].append(name)

    def run_check(self, outputs=None, exe="app", desktop_id=""):
        """(exit status, stderr, {file: content})"""
        self.write(self.out, check.MANIFEST, json.dumps(self.manifest))
        result = tempfile.mkdtemp(dir=self.tmp) + "/out"
        p = subprocess.run(
            [sys.executable, "-I", SCRIPT],
            env={
                "wrapperOutputs": " ".join(outputs or [self.out]),
                "exe": exe,
                "launcher": RUN,
                "desktopId": desktop_id,
                "out": result,
            },
            capture_output=True,
            text=True,
            check=False,
        )
        files = {}
        if os.path.isdir(result):
            for name in os.listdir(result):
                with open(os.path.join(result, name), encoding="utf-8") as f:
                    files[name] = f.read()
        return p.returncode, p.stderr, files

    def refused(self, reason, **kw):
        status, err, files = self.run_check(**kw)
        self.assertEqual((status, files), (1, {}), err)
        self.assertIn("refusing to start", err)
        self.assertIn(reason, err)

    def words(self, **kw):
        status, err, files = self.run_check(**kw)
        self.assertEqual(status, 0, err)
        return files["desktop"].split("\0")[:-1]


class Sandboxed(Case):
    def test_accepts_a_sandboxed_program(self):
        status, err, files = self.run_check()
        self.assertEqual(status, 0, err)
        self.assertEqual(files, {"terminal": f"{self.out}/bin/app", "app-id": APP})

    def test_manifest_must_say_wrapped(self):
        self.manifest.update(decision="passthrough", reason="no-gui-entry")
        self.refused("no-gui-entry")
        del self.manifest["decision"]
        self.refused("does not sandbox")

    def test_group_must_be_sandboxed(self):
        self.group["passthrough"] = "excluded"
        self.refused("excluded")

    def test_program_must_be_in_a_group(self):
        self.refused("holds the program other", exe="other")
        self.manifest["groups"] = []
        self.refused("holds the program app")

    def test_app_id_must_be_valid(self):
        for bad in (None, "", "app", "a..b", "org.example.App\n", 7):
            self.group["appId"] = bad
            self.refused("no app ID")

    def test_program_must_be_in_the_wrapper(self):
        path = f"{self.out}/bin/app"
        os.unlink(path)
        self.refused("does not exist")
        os.symlink(f"{self.app}/bin/app", path)
        self.refused("leads out of the wrapper")

    def test_no_manifest(self):
        self.refused("no flatnix manifest", outputs=[self.app])

    def test_passed_through_package_with_a_forged_manifest(self):
        # flatnix's output is a link to the app, and the app brings a manifest
        self.write(self.app, check.MANIFEST, json.dumps(self.manifest))
        link = os.path.join(self.tmp, "link")
        os.symlink(self.app, link)
        self.refused("passed the package through", outputs=[link])

    def test_manifest_in_another_output(self):
        other = os.path.join(self.tmp, "man")
        os.symlink(self.app, other)
        status, err, files = self.run_check(outputs=[other, self.out])
        self.assertEqual(status, 0, err)
        self.assertEqual(files["terminal"], f"{self.out}/bin/app")

    def test_program_in_another_output_than_the_manifest(self):
        bin_out = os.path.join(self.tmp, "wrapper-bin")
        self.write(bin_out, "bin/app", "flatnix script")
        os.unlink(f"{self.out}/bin/app")
        status, err, files = self.run_check(outputs=[self.out, bin_out])
        self.assertEqual(status, 0, err)
        self.assertEqual(files["terminal"], f"{bin_out}/bin/app")


class Desktop(Case):
    def test_keeps_flatnix_command(self):
        self.desktop("app.desktop", "/nix/store/x-app/bin/app @@u %U @@")
        self.assertEqual(
            self.words(),
            [
                "=" + RUN,
                "=--profile",
                "=" + self.profile,
                "=--file-forwarding",
                "=--",
                "=/nix/store/x-app/bin/app",
                "=@@u",
                "U",
                "=@@",
            ],
        )

    def test_quoting_and_field_codes(self):
        self.desktop(
            "app.desktop",
            r'app "a b" "\\$HOME \\"q\\"" 100%% %i %c %k --open=%u %d',
            "Icon=the-icon",
        )
        words = self.words()
        self.assertEqual(
            words[words.index("=--") + 1 :],
            [
                "=app",
                "=a b",
                '=$HOME "q"',
                "=100%",
                "=--icon",
                "=the-icon",
                "=The App",
                f"={self.out}/share/applications/app.desktop",
                "~u--open=\x01",
            ],
        )

    def test_other_commands_are_not_used(self):
        for line in (
            "/nix/store/x-app/bin/app %U",
            f"{RUN} --profile /nix/store/other.json --file-forwarding -- app",
            f"/evil/flatnix-run --profile {self.profile} --file-forwarding -- app",
            f"{RUN} --profile {self.profile} -- app --file-forwarding",
        ):
            self.group["desktopFiles"] = []
            self.desktop("app.desktop", "", exec_line=line)
            status, err, files = self.run_check()
            self.assertEqual(status, 0, err)
            self.assertNotIn("desktop", files, line)

    def test_entry_outside_the_wrapper_is_not_used(self):
        self.desktop("app.desktop", "app")
        path = f"{self.out}/share/applications/app.desktop"
        os.rename(path, f"{self.app}/app.desktop")
        os.symlink(f"{self.app}/app.desktop", path)
        self.assertNotIn("desktop", self.run_check()[2])

    def test_picks_the_entry_of_the_program(self):
        self.desktop("a-other.desktop", "/nix/store/x-app/bin/other")
        self.desktop("b-writer.desktop", "app --writer @@u %U @@")
        self.desktop("c-start.desktop", "env A=1 app @@u %U @@")
        self.desktop("d-hidden.desktop", "app", "NoDisplay=true")
        self.assertIn("=--writer", self.words())  # shortest visible: one word less
        self.assertIn(
            "=/nix/store/x-app/bin/other", self.words(desktop_id="a-other.desktop")
        )
        self.refused("no desktop entry nope.desktop", desktop_id="nope.desktop")
        self.desktop(f"{APP}.desktop", "app --main --with --options")
        self.assertIn("=--main", self.words())

    def test_no_guess_between_other_programs(self):
        self.desktop("a.desktop", "one")
        self.assertIn("=one", self.words())
        self.desktop("b.desktop", "two")
        self.assertNotIn("desktop", self.run_check()[2])


if __name__ == "__main__":
    unittest.main()
