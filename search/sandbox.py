"""The sandbox of flatnix: is it in use, and does a program really start in it?

flatnix (https://github.com/WitteShadovv/flatnix) puts installed apps in a sandbox. On
such a computer run.py starts a picked app only through a wrapper that the command
`flatnix run --print-wrapper` has built and checked. This file has what that needs
apart from running Nix.

Rules for this file:
  - Nothing in the home directory may lead to a start without the sandbox, because an app
    can have write access to it. So Nix gets no settings, registry or cache from there,
    and what the search remembers is in `directory`.
  - One exception: with Home Manager alone and without its option for the search, only a
    file in the home directory tells that flatnix is there. No app starts then. Without
    that file, apps start as on a computer without flatnix.
  - Every wrapper is checked again before a start.
"""

import binascii
import json
import os
import pwd
import re
import stat

# The Home Manager module puts the path of flatnix's command here, and a directory with
# Nix. On NixOS both are found at their fixed places.
FLATNIX = ""
NIX = ""
# And here a directory with nix/registry.json, if `nix.registry` has something
CONFIG = ""

# flatnix writes the first file on NixOS whenever it sandboxes apps, also through Home
# Manager. The second one is in the data directory with Home Manager alone. `flatnix run`
# is turned on where wrap.nix lies next to them.
SYSTEM_DIRECTORY = "/etc/flatnix"
SYSTEM_MARKER = "apps.json"
USER_MARKER = "report.txt"
WRAP_FILE = "wrap.nix"

SYSTEM_COMMAND = "/run/current-system/sw/bin/flatnix"
SYSTEM_NIX = "/etc/nix"
# Only root can write there
NIX_DIRECTORIES = [
    "/run/current-system/sw/bin",
    "/nix/var/nix/profiles/default/bin",
    "/usr/bin",
    "/bin",
]

# Directories of the user that flatnix never shows to an app, whatever its permissions
# are. The Nix daemon makes the first one. The second one is empty after a restart.
DIRECTORIES = ["/nix/var/nix/gcroots/per-user/{name}", "/run/user/{uid}"]

# All that Nix gets from the environment of the user
PASSED_ON = ["NIX_SSL_CERT_FILE", "SSL_CERT_FILE"]
PASSED_ON += ["http_proxy", "https_proxy", "ftp_proxy", "all_proxy", "no_proxy"]
PASSED_ON += ["HTTP_PROXY", "HTTPS_PROXY", "FTP_PROXY", "ALL_PROXY", "NO_PROXY"]

MANIFEST = "nix-support/flatnix-manifest.json"
# What flatnix calls an app without --app-id
RUN_ID = "org.flatnix.run."

# Packages made with buildFHSEnv need a few more tools to build their wrapper, 19 MB
# with nixpkgs a349d4b. The others need nothing that flatnix has not installed.
FHS_TOOLS = 20_000_000

# `flatnix run` takes only flakes. This one has a single package, the same that the
# lookup of run.py found. The values are data in a file next to it, never Nix code.
FLAKE = """\
# Written by deferred-apps for `flatnix run`
{
  outputs =
    { self }:
    let
      request = builtins.fromJSON (builtins.readFile ./request.json);
      nixpkgs = builtins.fetchTree {
        type = "path";
        path = request.nixpkgs;
        inherit (request) narHash;
      };
      pkgs = import nixpkgs.outPath {
        inherit (request) system;
        config = { allowUnfree = true; };
        overlays = [ ];
      };
      inherit (pkgs) lib;
      package = lib.attrByPath (lib.splitString "." request.attribute) null pkgs;
    in
    {
      packages.${request.system}.default =
        if (lib.getBin package).outPath != request.outpath then
          throw "deferred-apps: this is not the accepted package"
        else
          # flatnix checks and starts the program with this name
          package // { meta = package.meta // { mainProgram = request.program; }; };
    };
}
"""


class Refused(Exception):
    """This is not a wrapper with a sandbox."""


class Sandbox:
    """The sandbox for one app."""

    def __init__(self, command, app_id):
        self.command = command  # None: nobody has told where it is
        self.app_id = app_id  # an app on Flathub that gives the permissions, or None
        # Changes with the settings of flatnix, which are a part of its command
        self.key = f"{os.path.realpath(command or '/')} {app_id or '-'}"


def user_directory():
    data = os.environ.get("XDG_DATA_HOME") or ""
    if not data.startswith("/"):
        data = os.path.expanduser("~/.local/share")
    return os.path.join(data, "flatnix")


def is_used():
    """Do the apps of this computer run in the sandbox of flatnix?"""
    return (
        bool(FLATNIX)
        or os.path.lexists(os.path.join(SYSTEM_DIRECTORY, SYSTEM_MARKER))
        or os.path.lexists(os.path.join(user_directory(), USER_MARKER))
    )


def command():
    if FLATNIX:
        return FLATNIX
    if os.path.lexists(os.path.join(SYSTEM_DIRECTORY, SYSTEM_MARKER)):
        return SYSTEM_COMMAND
    return None


def is_blocked():
    """Will flatnix refuse every app? For the results of a search, which start nothing.

    run.py asks flatnix itself.
    """
    return is_used() and (
        command() is None
        or not any(
            os.path.lexists(os.path.join(directory, WRAP_FILE))
            for directory in (SYSTEM_DIRECTORY, user_directory())
        )
    )


def find(app_id):
    """The sandbox for an app, or None on a computer without flatnix."""
    return Sandbox(command(), app_id) if is_used() else None


def nix_path():
    """Where Nix is. The PATH of the user can have directories that apps may write to."""
    return ":".join(filter(None, [*NIX_DIRECTORIES, NIX]))


def directory():
    """Where the search keeps its files on a computer with flatnix. Raises an OSError."""
    user = pwd.getpwuid(os.getuid())
    for pattern in DIRECTORIES:
        path = pattern.format(name=user.pw_name, uid=user.pw_uid)
        try:
            info = os.lstat(path)
        except OSError:
            continue
        others_write = info.st_mode & (stat.S_IWGRP | stat.S_IWOTH)
        if (
            stat.S_ISDIR(info.st_mode)
            and info.st_uid == user.pw_uid
            and not others_write
        ):
            return path
    raise FileNotFoundError(f"no directory that apps cannot change: {DIRECTORIES}")


def environment():
    """What Nix gets instead of the environment of the user.

    Its settings there can name a library that Nix loads, its registry and its cache can
    lead to another nixpkgs, and git runs programs from its own settings.
    """
    home = os.path.join(directory(), "deferred-apps", "nix")
    os.makedirs(home, mode=0o700, exist_ok=True)
    given = {name: os.environ[name] for name in PASSED_ON if name in os.environ}
    if CONFIG:
        given["XDG_CONFIG_HOME"] = CONFIG
    return {
        **given,
        "HOME": home,
        "NIX_USER_CONF_FILES": os.devnull,
        "PATH": nix_path(),
    }


def sri_hash(text):
    """sha256:<base 32 of Nix> as sha256-<base 64>. Raises a ValueError."""
    letters = "0123456789abcdfghijklmnpqrsvwxyz"
    kind, _, digits = text.partition(":")
    if kind != "sha256" or len(digits) != 52:
        raise ValueError(f"not a hash: {text}")
    number = 0
    for digit in digits:
        number = number * 32 + letters.index(digit)
    # Nix writes the last byte first
    encoded = binascii.b2a_base64(number.to_bytes(32, "little"), newline=False)
    return "sha256-" + encoded.decode()


def flake_files(**request):
    return {
        "flake.nix": FLAKE,
        "request.json": json.dumps(request, indent=2, sort_keys=True) + "\n",
    }


def has_only(directory, files):
    """Is this what was written? Somebody could have changed it on its way."""
    try:
        if sorted(os.listdir(directory)) != sorted(files):
            return False
        for name, text in files.items():
            with open(os.path.join(directory, name), encoding="utf-8") as file:
                if file.read() != text:
                    return False
    except (OSError, ValueError):
        return False
    return True


def sandboxed_program(wrapper, program, app_id):
    """The path of the program in a wrapper of flatnix. Raises Refused.

    The rules are those of `flatnix run` and of ../lib/flatnix-check.py: the manifest
    says "wrapped", a group that is not passed through has the program, and the program
    lies in the wrapper itself.
    """

    def inside(path):
        path = os.path.join(wrapper, path)
        real = os.path.realpath(path)
        if not real.startswith(wrapper + "/") or not os.path.isfile(real):
            raise Refused(f"{path} is missing, or it is not a part of the wrapper")
        return path

    try:
        with open(inside(MANIFEST), encoding="utf-8") as file:
            manifest = json.load(file)
    except (OSError, ValueError, RecursionError) as error:
        raise Refused(f"the manifest cannot be read: {error}") from None
    try:
        if manifest["decision"] != "wrapped":
            raise Refused(f"it is not wrapped: {manifest.get('reason')}")
        group = next(g for g in manifest["groups"] if program in g["bins"])
        if group.get("passthrough") is not None:
            raise Refused(f"{program} is not sandboxed: {group['passthrough']}")
        given = group["appId"]
        right = given == app_id if app_id else given.startswith(RUN_ID)
    except StopIteration:
        raise Refused(f"no sandbox has the program {program}") from None
    except (AttributeError, LookupError, TypeError) as error:
        raise Refused(f"the manifest makes no sense: {error!r}") from None
    if not right:
        raise Refused(f"it is a sandbox for {given}")
    return inside(os.path.join("bin", program))


def wrapper_of(path, store_directory, program):
    """/nix/store/<hash>-<name> of /nix/store/<hash>-<name>/bin/<program>, or None."""
    wrapper = path.removesuffix(f"/bin/{program}")
    pattern = re.escape(store_directory) + r"/[0-9a-z]{32}-[A-Za-z0-9+._?=-]{1,211}"
    return wrapper if wrapper != path and re.fullmatch(pattern, wrapper) else None
