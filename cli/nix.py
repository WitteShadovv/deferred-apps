"""Questions to Nix, and commands that it runs."""

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.parse
from dataclasses import dataclass, field

from common import (
    ANSI_RE,
    EXIT_NO_NIX,
    STORE_DIR,
    STORE_PATH_RE,
    CliError,
    clean,
)

LOGIN_RE = re.compile(r"(?<=:)//[^/\s'\"]*@")
NIX_FALLBACK_DIRS = ("/run/current-system/sw/bin", "/nix/var/nix/profiles/default/bin")

# `nix --offline` turns off the binary caches, but it still downloads flakes that
# are not cached yet. These settings stop curl and git as well.
OFFLINE_ENV = {
    **{
        name: "http://127.0.0.1:9"
        for scheme in ("http", "https", "all")
        for name in (f"{scheme}_proxy", f"{scheme}_proxy".upper())
    },
    "no_proxy": "",
    "NO_PROXY": "",
    "GIT_ALLOW_PROTOCOL": "file",
}
# By-name apps need these features, also where the settings do not enable them
FEATURE_ARGS = ["--extra-experimental-features", "nix-command flakes"]
OFFLINE_ARGS = ["--offline", "--option", "download-attempts", "1"]

DRV_RE = re.compile(re.escape(STORE_DIR) + r"/[0-9a-z]{32}-[A-Za-z0-9+._?=-]+\.drv")

FETCHED_RE = re.compile(
    r"will be fetched \(([0-9.]+) ([KMGT]?i?B) download, ([0-9.]+) ([KMGT]?i?B) unpacked\)"
)
NO_CACHE = "in no cache"
UNITS = {"B": 1, "KiB": 1024, "MiB": 1024**2, "GiB": 1024**3, "TiB": 1024**4}


@dataclass
class Evaluation:
    """Store paths of an app. `paths` is None when they cannot be found out."""

    paths: list | None
    reason: str | None = None
    # Derivations that build the paths. They need not be in the store.
    drv_paths: list = field(default_factory=list)
    impure: bool = False


def path_name(path):
    return path[len(STORE_DIR) + 34 :]


def store_root(path):
    """The store path that a file is in, or None."""
    root = "/".join(path.split("/")[: STORE_DIR.count("/") + 2])
    return root if STORE_PATH_RE.fullmatch(root) else None


def error_summary(stderr):
    """The most useful line of an error message of Nix."""
    lines = [line.strip() for line in ANSI_RE.sub("", stderr or "").splitlines()]
    errors = [line for line in lines if line.startswith("error:") and len(line) > 6]
    lines = errors or [line for line in lines if line]
    # Addresses of binary caches can hold a password
    return LOGIN_RE.sub("//", lines[-1] if lines else "no error message")[:300]


def hide_secrets(url):
    """Cache URLs can hold a password or a token."""
    parts = urllib.parse.urlsplit(url)
    return urllib.parse.urlunsplit(
        (parts.scheme, parts.netloc.rpartition("@")[2], parts.path, "", "")
    )


def chunks(items, size=500):
    for start in range(0, len(items), size):
        yield items[start : start + size]


class Nix:
    def __init__(self):
        self.evaluations = {}

    @staticmethod
    def find(tool):
        found = shutil.which(tool)
        for directory in NIX_FALLBACK_DIRS:
            found = found or shutil.which(tool, path=directory)
        if not found:
            raise CliError(f"'{tool}' was not found, is Nix installed?", EXIT_NO_NIX)
        return found

    def run(
        self,
        tool,
        *args,
        env=None,
        timeout=None,
        show_errors=False,
        echo_errors=False,
    ):
        """Run a Nix command. With show_errors, its stderr goes to the user. With
        echo_errors, the user sees it and the caller gets it as well."""
        command = [self.find(tool), *args]
        if tool == "nix" and args != ("--version",):
            command += FEATURE_ARGS
        try:
            if echo_errors:
                return self.run_and_echo(command)
            return subprocess.run(
                command,
                env={**os.environ, **(env or {})},
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=None if show_errors else subprocess.PIPE,
                encoding="utf-8",
                errors="replace",
                timeout=timeout,
                check=False,
            )
        except subprocess.TimeoutExpired:
            return subprocess.CompletedProcess(
                command, 124, "", "error: no answer in time"
            )
        except OSError as error:
            raise CliError(
                f"cannot run {tool}: {error.strerror}", EXIT_NO_NIX
            ) from None

    @staticmethod
    def run_and_echo(command):
        lines = []
        with (
            tempfile.TemporaryFile("w+", encoding="utf-8", errors="replace") as output,
            subprocess.Popen(
                command,
                stdin=subprocess.DEVNULL,
                stdout=output,
                stderr=subprocess.PIPE,
                encoding="utf-8",
                errors="replace",
            ) as process,
        ):
            for line in process.stderr:
                lines.append(line)
                print(clean(line.rstrip("\n")), file=sys.stderr, flush=True)
            process.wait()
            output.seek(0)
            return subprocess.CompletedProcess(
                command, process.returncode, output.read(), "".join(lines)
            )

    def query(self, *args, timeout=None):
        """Lines printed by a nix-store command that only reads the local store."""
        result = self.run("nix-store", *args, timeout=timeout)
        if result.returncode != 0:
            raise CliError(
                f"nix-store failed: {error_summary(result.stderr)}", EXIT_NO_NIX
            )
        return result.stdout.splitlines()

    def invalid(self, paths, timeout=None):
        """Which of these paths are not in the store. A directory that exists can
        be a leftover or a download in progress, so ask Nix."""
        missing = set()
        for part in chunks(sorted(set(paths))):
            missing.update(
                self.query(
                    "--check-validity", "--print-invalid", *part, timeout=timeout
                )
            )
        return missing

    def pending_builds(self, drv_path):
        """The recipes that a build of this one would still run."""
        result = self.run("nix", "build", "--no-link", "--dry-run", f"{drv_path}^out")
        if result.returncode != 0:
            raise CliError(f"nix failed: {error_summary(result.stderr)}")
        return {match[0] for match in DRV_RE.finditer(result.stderr)}

    def closure(self, paths):
        return set(self.query("-qR", *paths))

    def sizes(self, paths):
        sizes = {}
        for part in chunks(sorted(set(paths))):
            sizes.update(zip(part, map(int, self.query("-q", "--size", *part))))
        return sizes

    def evaluate(self, app, online=False):
        """Find the store paths of an app without downloading the package."""
        if app.mode == "package":
            return Evaluation(
                app.out_paths, drv_paths=[app.drv_path] if app.drv_path else []
            )
        key = (app.installable, online)
        if key not in self.evaluations:
            self.evaluations[key] = self.evaluate_flake(app, online)
        return self.evaluations[key]

    def evaluate_flake(self, app, online):
        env = {} if online else dict(OFFLINE_ENV)
        args = ["build", "--dry-run", "--json", "--no-link"]
        if not online:
            args += OFFLINE_ARGS
        result = self.run("nix", *args, app.installable, env=env)
        impure = False
        if result.returncode != 0 and "NIXPKGS_ALLOW_UNFREE" in (result.stderr or ""):
            # A launcher for an unfree package only exists if allowUnfree is set,
            # and it does the same
            impure = True
            env["NIXPKGS_ALLOW_UNFREE"] = "1"
            result = self.run("nix", *args, "--impure", app.installable, env=env)
        if result.returncode != 0:
            return Evaluation(None, error_summary(result.stderr))
        try:
            items = json.loads(result.stdout)
            paths = [path for item in items for path in item["outputs"].values()]
            drv_paths = [item["drvPath"] for item in items]
        except (ValueError, TypeError, KeyError, AttributeError):
            paths = drv_paths = []
        if not paths or not all(
            isinstance(path, str) and STORE_PATH_RE.fullmatch(path)
            for path in paths + drv_paths
        ):
            return Evaluation(None, "Nix did not print the store paths")
        return Evaluation(paths, None, drv_paths, impure)

    def dry_run(self, targets):
        """What `nix-store -r` would do: (download, unpacked, builds, error)"""
        result = self.run("nix-store", "-r", "--dry-run", *targets, env={"LC_ALL": "C"})
        output = result.stderr or ""
        if result.returncode != 0 or "don't know how to build" in output:
            problems = [
                line
                for line in output.splitlines()
                if line.startswith(("warning:", "error:")) and "http" in line
            ]
            return (
                None,
                None,
                False,
                error_summary(problems[-1]) if problems else NO_CACHE,
            )
        builds = "will be built" in output
        match = FETCHED_RE.search(output)
        if match:
            download, download_unit, unpacked, unpacked_unit = match.groups()
            return (
                round(float(download) * UNITS[download_unit]),
                round(float(unpacked) * UNITS[unpacked_unit]),
                builds,
                None,
            )
        if builds:
            return 0, 0, True, None
        return None, None, False, "the output of Nix was not understood"


def nix_settings(nix):
    """All settings, or an empty dict if the nix command cannot show them."""
    for command in (["config", "show"], ["show-config"]):
        result = nix.run("nix", *command, "--json", timeout=30)
        if result.returncode == 0:
            try:
                return {
                    name: item["value"]
                    for name, item in json.loads(result.stdout).items()
                }
            except (ValueError, KeyError, TypeError, AttributeError):
                break
    return {}
