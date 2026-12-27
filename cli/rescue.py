"""Rescue: one build without a package that fails."""

import json
import os
import re
import sys
from dataclasses import dataclass

from common import (
    ANSI_RE,
    EXIT_FAILED,
    EXIT_OK,
    EXIT_USAGE,
    FLAKE_REF_RE,
    STORE_PATH_RE,
    CliError,
    confirm,
    say,
)
from nix import DRV_RE, Nix, error_summary, path_name

# The build replaces this with the directory of rescue.nix and the source of the launchers
RESCUE_DIR = os.path.dirname(os.path.abspath(__file__))

CONFIGURATION_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._@+-]{0,200}")
REFUSED_RE = re.compile(
    r"is marked as (broken|insecure)|has an unfree license|is not available on"
)
KINDS = {"nixos": "nixosConfigurations", "home-manager": "homeConfigurations"}


@dataclass
class Failure:
    drv_path: str
    details: list

    @property
    def name(self):
        return path_name(self.drv_path).removesuffix(".drv")


class Configuration:
    """A NixOS or Home Manager configuration in a flake."""

    def __init__(self, nix, reference, impure):
        flake, _, name = reference.partition("#")
        name = name or os.uname().nodename
        if not FLAKE_REF_RE.fullmatch(flake) or not CONFIGURATION_RE.fullmatch(name):
            raise CliError("give a flake and a name, such as .#myhost", EXIT_USAGE)
        self.nix = nix
        self.flake = flake
        self.name = name
        self.kind = None
        # The flake stays as it is, also without a complete lock file
        self.args = ["--no-write-lock-file", *(["--impure"] if impure else [])]

    def evaluate(self, kind, arguments):
        """Apply rescue.nix to the configuration. Returns (value, error)."""
        with open(f"{RESCUE_DIR}/rescue.nix", encoding="utf-8") as file:
            function = file.read()
        result = self.nix.run(
            "nix",
            "eval",
            "--json",
            *self.args,
            f'{self.flake}#{KINDS[kind]}."{self.name}"',
            "--apply",
            f'machine: let result = ({function}) {{ kind = "{kind}"; {arguments} }} machine; '
            "in { inherit (result) build original; packages = result.packages or [ ]; }",
        )
        if result.returncode != 0:
            return None, result.stderr or ""
        try:
            value = json.loads(result.stdout)
            if DRV_RE.fullmatch(value["build"]):
                return value, None
        except (ValueError, KeyError, TypeError):
            pass
        return None, "error: the output of Nix was not understood"

    def describe(self):
        for kind in KINDS:
            value, error = self.evaluate(kind, "")
            if error is None:
                self.kind = kind
                return value
            if "does not provide attribute" not in error:
                refused = REFUSED_RE.search(error)
                raise CliError(
                    f"{error_summary(error)} -- "
                    + (
                        "Nix refuses this package, so there is nothing to build. Rescue "
                        "cannot help: change the configuration."
                        if refused
                        else "The configuration itself has an error. Rescue only helps when a "
                        "package cannot be built or downloaded."
                    )
                )
        raise CliError(
            f"{self.flake} has no NixOS or Home Manager configuration '{self.name}'"
        )

    def without(self, drv_path, build_drv):
        """The recipe of the same configuration with a launcher for a package."""
        source = f"{RESCUE_DIR}/source"
        result = self.nix.run("nix", "hash", "path", source)
        if result.returncode != 0:
            raise CliError(f"nix failed: {error_summary(result.stderr)}")
        value, error = self.evaluate(
            self.kind,
            f'drvPath = "{drv_path}"; source = builtins.fetchTree {{ type = "path"; '
            f'path = "{source}"; narHash = "{result.stdout.strip()}"; }};',
        )
        if error is not None:
            raise CliError(
                f"the configuration does not work with a launcher: {error_summary(error)}"
            )
        # The build before can have taken hours
        if value["original"] != build_drv:
            raise CliError(
                "the configuration has changed in the meantime. Start rescue again."
            )
        return value["build"]


def build(nix, drv_path):
    """Build everything that can be built. Returns the path or None, and messages."""
    command = ["build", "--no-link", "--print-out-paths", "--keep-going"]
    result = nix.run("nix", *command, f"{drv_path}^out", echo_errors=True)
    path = result.stdout.strip()
    if result.returncode == 0 and STORE_PATH_RE.fullmatch(path):
        return path, ""
    return None, result.stderr


def find_failures(nix, messages):
    """The recipes that failed themselves, not because of another one."""
    details = {}
    current = None
    for line in ANSI_RE.sub("", messages).splitlines():
        text = line.strip()
        if text.startswith("error"):
            found = DRV_RE.search(text)
            current = details.setdefault(found[0], []) if found else None
            if found:
                text = text.replace(found[0], "").replace("''", "").strip()
                current.append(text)
        elif current is not None and text.startswith(("Reason:", ">")):
            current.append(text)
    return [
        Failure(drv_path, lines)
        for drv_path, lines in details.items()
        if not nix.closure([drv_path]) & (set(details) - {drv_path})
    ]


def failure_reason(failure):
    """At most the reason and the last lines of the log."""
    reasons = [line for line in failure.details if line.startswith("Reason:")]
    log = [line for line in failure.details if line.startswith(">") and line != ">"]
    return [*(reasons or failure.details)[:1], *log[-3:]]


def needed_directly_by(nix, drv_path, pending):
    """Names of the recipes in `pending` that use this one."""
    users = set(nix.query("-q", "--referrers", drv_path)) - {drv_path}
    names = {path_name(path).removesuffix(".drv") for path in users & pending}
    return ", ".join(sorted(names)[:3]) or "the configuration itself"


def find_replaceable(nix, failures, value):
    """The one installed app that all failures belong to. Raises CliError."""
    # Not everything that refers to a recipe needs it: with keepDrv, a launcher is
    # built and only contains the recipe of its app
    pending = nix.pending_builds(value["build"])
    owners = {}
    for failure in failures:
        affected = set(nix.query("-q", "--referrers-closure", failure.drv_path))
        found = {
            item["drvPath"]: item
            for item in value["packages"]
            if item["drvPath"] in affected & pending
        }
        if not found:
            user = needed_directly_by(nix, failure.drv_path, pending)
            raise CliError(
                f"{failure.name} is not part of an installed app, it is needed by {user}. "
                "A launcher cannot replace that."
            )
        if len(found) > 1:
            names = ", ".join(sorted({item["name"] for item in found.values()})[:5])
            raise CliError(
                f"several installed packages need {failure.name}: {names}. "
                "Rescue replaces only one app."
            )
        owners.update(found)
    if len(owners) > 1:
        names = ", ".join(sorted(item["name"] for item in owners.values()))
        raise CliError(f"more than one app failed: {names}. Rescue replaces only one.")
    app = next(iter(owners.values()))
    if not app["program"]:
        raise CliError(
            f"{app['name']} does not say which program it starts, so it is a library or "
            "something else that a launcher cannot replace."
        )
    return app


def cmd_rescue(args):
    nix = Nix()
    configuration = Configuration(nix, args.flake, args.impure)
    say(f"Evaluating {configuration.name}")
    sys.stdout.flush()
    value = configuration.describe()
    say("Building it, to find what fails")
    sys.stdout.flush()
    path, messages = build(nix, value["build"])
    if path:
        say()
        say(f"Nothing fails, so there is nothing to rescue: {path}")
        return EXIT_OK

    failures = find_failures(nix, messages)
    if not failures:
        raise CliError("Nix failed, but did not say which package is the reason")
    say()
    for failure in failures:
        say(f"Failed: {failure.name}")
        for line in failure_reason(failure):
            say(f"  {line}")
    sys.stdout.flush()
    app = find_replaceable(nix, failures, value)
    rescued = configuration.without(app["drvPath"], value["build"])
    pending = nix.pending_builds(rescued)
    remaining = pending & {failure.drv_path for failure in failures}
    if remaining:
        needed = app["drvPath"]
        if needed not in pending:
            needed = min(remaining)
        raise CliError(
            f"{app['name']} is also needed by {needed_directly_by(nix, needed, pending)}, "
            "so the build would still fail with a launcher."
        )

    places = sorted(
        {p["place"] for p in value["packages"] if p["drvPath"] == app["drvPath"]}
    )
    say()
    say(f"Only the app {app['name']} needs it, installed for: {', '.join(places)}.")
    say(
        f"Rescue can build the same configuration with a launcher for {app['name']} instead. "
        "The launcher gets the app when you open it, which fails as long as the problem lasts."
    )
    say(
        "This is for one build. Your files stay as they are, and the next normal rebuild "
        "tries the real package again."
    )
    sys.stdout.flush()
    if not args.yes and not confirm(
        f"Build with a launcher instead of {app['name']}?",
        "nothing was built. Add --yes to build with the launcher.",
    ):
        say("Nothing was built.")
        return EXIT_FAILED

    path, messages = build(nix, rescued)
    if not path:
        names = [failure.name for failure in find_failures(nix, messages)]
        raise CliError(f"this build failed as well: {', '.join(names) or 'see above'}")
    say()
    say(f"Built, with a launcher instead of {app['name']}: {path}")
    say("Nothing is active yet. To switch to it, run:")
    print()
    if configuration.kind == "nixos":
        say(f"  sudo nix-env -p /nix/var/nix/profiles/system --set {path} \\")
        say(f"    && sudo {path}/bin/switch-to-configuration switch")
    else:
        say(f"  {path}/activate")
    print()
    say(
        "Do it before the next garbage collection, which can remove the result. "
        f"The next normal rebuild tries the real {app['name']} again."
    )
    return EXIT_OK
