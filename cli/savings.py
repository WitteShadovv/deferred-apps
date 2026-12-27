"""Savings: what deferring the apps of this computer would free."""

import json
import os
import re
from dataclasses import dataclass, field

from common import (
    ATTR_RE,
    EXIT_NO_NIX,
    EXIT_NO_SUCH_APP,
    EXIT_OK,
    NAME_RE,
    STORE_DIR,
    CliError,
    human_size,
    print_json,
    print_table,
    read_menu_entry,
    say,
    state_home,
    user_name,
    warn,
)
from nix import (
    OFFLINE_ARGS,
    OFFLINE_ENV,
    Nix,
    chunks,
    error_summary,
    hide_secrets,
    nix_settings,
    path_name,
    store_root,
)

# Packages that only collect others. An app is what such an environment links to,
# and an app that is deferred disappears from all of them.
ENVIRONMENT_NAMES = {
    "system-path",
    "user-environment",
    "profile",
    "home-manager-path",
}
# Lists that are generated from everything installed, so they keep nothing: the
# manual pages of NixOS, and those of flatnix and nixos-selinux
INDEX_NAMES = {"man-paths", "flatnix-apps-index.json", "selinux-labels"}
# A launcher does not provide these, so a package that has them should stay
INTEGRATION_DIRS = (
    "etc/udev/rules.d",
    "lib/udev/rules.d",
    "lib/systemd/system",
    "lib/systemd/user",
    "share/systemd/user",
    "share/dbus-1/system-services",
    "share/xdg-desktop-portal/portals",
)
# More than this from no cache, and the first launch would be a real build. Wrapper
# scripts are often made on the computer itself and are far smaller.
LOCAL_BUILD_LIMIT = 10 * 1024**2


@dataclass
class StoreInfo:
    size: int
    references: set
    deriver: str | None
    # "cache" when a cache signed it, "local" when it was built here, or "unknown"
    source: str


@dataclass
class InstalledApp:
    name: str
    path: str
    # The path and other outputs of the same package that are installed as well
    installed: set
    desktop_ids: list = field(default_factory=list)
    profiles: list = field(default_factory=list)
    # Everything that only this app needs
    freed: set = field(default_factory=set)
    needed_by: list = field(default_factory=list)
    attr: str | None = None
    unfree: bool = False


def package_name(path):
    """The name without the version, split like Nix does it."""
    name = re.split(r"-(?![a-zA-Z])", path_name(path), maxsplit=1)[0]
    return name.removesuffix("-wrapped") or name


def store_hops(path):
    """The store paths that a file is found through, one symlink after the other."""
    hops = []
    for _ in range(64):
        root = store_root(path)
        if root is None:
            break
        if root not in hops:
            hops.append(root)
        current = root
        parts = path[len(root) :].strip("/").split("/")
        for index, part in enumerate(parts):
            current = os.path.join(current, part)
            if os.path.islink(current):
                target = os.path.join(os.path.dirname(current), os.readlink(current))
                path = os.path.normpath(os.path.join(target, *parts[index + 1 :]))
                break
        else:
            break
    return hops


def is_menu_entry(path):
    values = read_menu_entry(path) or {}
    return values.get("Type") == "Application" and "true" not in (
        values.get("NoDisplay"),
        values.get("Hidden"),
    )


def installed_profiles():
    """Pairs of a label and the directory of a profile of the system or the user."""
    home = os.path.expanduser("~")
    user = user_name()
    profiles = [("system", "/run/current-system/sw")]
    if NAME_RE.fullmatch(user):
        profiles.append(("user", f"/etc/profiles/per-user/{user}"))
    profiles += [
        ("user", f"{home}/.nix-profile"),
        ("user", f"{state_home()}/nix/profile"),
        ("system", "/nix/var/nix/profiles/default"),
    ]
    return [(label, path) for label, path in profiles if os.path.exists(path)]


def installed_roots():
    """Store paths that are in use, apart from old generations."""
    roots = ["/run/current-system", f"{state_home()}/home-manager/gcroots/current-home"]
    roots += [path for _, path in installed_profiles()]
    # Nix refuses all paths if one is gone, for example after a home directory was copied
    # to another computer
    found = {store_root(os.path.realpath(p)) for p in roots if os.path.exists(p)}
    return sorted(found - {None})


def parse_path_info(text):
    """The output of `nix path-info --json`, which differs between versions."""
    data = json.loads(text)
    if isinstance(data, list):
        data = {item["path"]: item for item in data if item.get("valid", True)}
    data = data.get("info", data)
    result = {}
    for path, item in data.items():
        if item is None:
            continue
        signatures = item.get("signatures") or []
        source = "local" if item.get("ultimate") else "unknown"
        deriver = item.get("deriver")
        result[os.path.join(STORE_DIR, path)] = StoreInfo(
            size=int(item["narSize"]),
            references={os.path.join(STORE_DIR, r) for r in item["references"]},
            deriver=os.path.join(STORE_DIR, deriver) if deriver else None,
            source="cache" if signatures else source,
        )
    return result


def path_info(nix, paths, *args):
    """StoreInfo of paths, or None when Nix fails."""
    # Versions before the option was added refuse it, later ones demand it
    for formats in (["--json-format", "1"], []):
        result = nix.run("nix", "path-info", "--json", *formats, *args, *paths)
        if result.returncode == 0:
            try:
                return parse_path_info(result.stdout)
            except (ValueError, KeyError, TypeError, AttributeError):
                raise CliError("the output of Nix was not understood") from None
    nix.path_info_error = error_summary(result.stderr)
    return None


def find_installed_apps(info):
    """Apps with a menu entry, the environments, and the number of launchers."""
    apps, environments, launchers = {}, set(), set()
    for label, profile in installed_profiles():
        directory = os.path.join(os.path.realpath(profile), "share/applications")
        for parent, _, files in os.walk(directory, followlinks=True):
            for file in sorted(files):
                entry = os.path.join(parent, file)
                if not file.endswith(".desktop"):
                    continue
                hops = store_hops(entry)
                members = [p for p in hops if path_name(p) not in ENVIRONMENT_NAMES]
                environments.update(p for p in hops if p not in members)
                if not members or members[0] not in info:
                    continue
                path = members[0]
                if path_name(path).startswith("deferred-"):
                    launchers.add(path)
                    continue
                if not is_menu_entry(entry):
                    continue
                app = apps.setdefault(
                    path, InstalledApp(package_name(path), path, {path})
                )
                if file[: -len(".desktop")] not in app.desktop_ids:
                    app.desktop_ids.append(file[: -len(".desktop")])
                if label not in app.profiles:
                    app.profiles.append(label)
    return sorted(apps.values(), key=lambda app: app.path), environments, launchers


def reachable(info, start, skip=frozenset()):
    seen = set(start) - skip
    todo = list(seen)
    while todo:
        for path in info[todo.pop()].references:
            if path not in seen and path not in skip and path in info:
                seen.add(path)
                todo.append(path)
    return seen


def compute_savings(info, roots, apps, environments):
    """Fill in `freed` and `needed_by`. Returns the apps that need each path.

    Deferring an app removes the links to it from the environments. A path becomes
    free when nothing else leads to it: no other app, service or setting.
    """
    environments = environments & set(info)
    members = set().union(*(info[env].references for env in environments))
    for app in apps:
        deriver = info[app.path].deriver
        if deriver:
            app.installed |= {p for p in members if info[p].deriver == deriver}
    linked = set().union(*(app.installed for app in apps))
    graph = {}
    for path, item in info.items():
        references = item.references
        if path in environments:
            references = references - linked
        elif path_name(path) in INDEX_NAMES:
            references = set()
        graph[path] = StoreInfo(item.size, references, item.deriver, item.source)
    # What stays even without any of the apps
    kept = reachable(graph, roots)
    users = {}
    for index, app in enumerate(apps):
        for path in reachable(graph, app.installed - kept, frozenset(kept)):
            users.setdefault(path, set()).add(index)
    for index, app in enumerate(apps):
        app.freed = {path for path, needed in users.items() if needed == {index}}
        if app.path not in app.freed:
            others = {apps[i].name for i in users.get(app.path, set()) - {index}}
            others |= {
                path_name(path)
                for path in kept
                if app.path in graph[path].references and path != app.path
            }
            app.needed_by = sorted(others)
    return users


def freed_together(info, users, chosen):
    return sum(info[path].size for path, needed in users.items() if needed <= chosen)


def look_up_attributes(nix, apps):
    """Find the names in the nixpkgs of this computer, without a network."""
    names = sorted({app.name for app in apps if ATTR_RE.fullmatch(app.name)})
    if not names:
        return
    # JSON strings without "$" and control characters are Nix strings as well
    listed = " ".join(json.dumps(name) for name in names)
    expression = f"""pkgs: builtins.listToAttrs (map (name: {{
      inherit name;
      value = builtins.concatMap (path:
        let
          package = pkgs.lib.attrByPath path null pkgs;
          # The name can also be that of a function or of a set of packages
          known = builtins.tryEval (
            pkgs.lib.isDerivation package && pkgs.lib.getName package == name
          );
        in
        if known.value then [ {{
          attr = pkgs.lib.concatStringsSep "." path;
          unfree = package.meta.unfree or false;
        }} ] else [ ]
      ) [ [ name ] [ "kdePackages" name ] ];
    }}) [ {listed} ])"""
    system = f"{os.uname().machine}-linux"
    result = nix.run(
        "nix",
        *["eval", "--json", *OFFLINE_ARGS],
        f"nixpkgs#legacyPackages.{system}",
        *["--apply", expression],
        env=OFFLINE_ENV,
        timeout=30,
    )
    if result.returncode != 0:
        return
    try:
        found = json.loads(result.stdout)
        for app in apps:
            for match in found.get(app.name, [])[:1]:
                if ATTR_RE.fullmatch(match["attr"]):
                    app.attr = match["attr"]
                    app.unfree = match["unfree"] is True
    except (ValueError, KeyError, TypeError, AttributeError):
        return


def check_caches(nix, info, paths):
    """Ask the configured caches which paths they have, and update the sources."""
    caches = [
        cache
        for cache in nix_settings(nix).get("substituters") or []
        if isinstance(cache, str) and not cache.startswith("-")
    ]
    if not caches:
        raise CliError("no binary cache is configured, or Nix does not show them")
    missing = set(paths)
    answered = False
    for cache in caches:
        absent = set()
        for part in chunks(sorted(missing)):
            result = nix.run(
                "nix-store",
                *["--store", cache, "--check-validity", "--print-invalid", *part],
                timeout=60,
            )
            if result.returncode != 0:
                warn(f"{hide_secrets(cache)}: {error_summary(result.stderr)}")
                break
            absent.update(result.stdout.splitlines())
        else:
            answered = True
            for path in missing - absent:
                info[path].source = "cache"
            missing &= absent
    if not answered:
        raise CliError("no binary cache answered, try again without --check-cache")
    for path in missing:
        info[path].source = "local"


def judge(app, info, min_size):
    """Whether to defer an app: a word for programs and a reason for people."""
    size = sum(info[path].size for path in app.freed)
    local = sum(info[p].size for p in app.freed if info[p].source == "local")
    if app.needed_by:
        shown = ", ".join(app.needed_by[:2])
        more = len(app.needed_by) - 2
        shown += f" and {more} more" if more > 0 else ""
        return "needed", f"keep, stays on the disk because of {shown}"
    if size < min_size:
        return "small", "keep, too small to be worth it"
    if app.unfree or local > LOCAL_BUILD_LIMIT:
        reason = "unfree, " if app.unfree else ""
        return "not-cached", f"keep, {reason}no binary cache has it"
    if any(os.path.isdir(os.path.join(app.path, d)) for d in INTEGRATION_DIRS):
        return "integration", "keep, it also installs services or device rules"
    if info[app.path].source == "unknown":
        return "defer", "defer if you rarely open it, but see --check-cache"
    return "defer", "defer if you rarely open it"


def config_block(apps):
    lines = [
        "programs.deferredApps = {",
        "  enable = true;",
        "  packages = with pkgs; [",
    ]
    names = {}
    for app in apps:
        names.setdefault(app.attr or app.name, app.attr is not None)
    for name, known in sorted(names.items()):
        lines.append(f"    {name}" + ("" if known else " # check this name"))
    return "\n".join([*lines, "  ];", "};"])


def cmd_savings(args):
    nix = Nix()
    roots = installed_roots()
    if not roots:
        raise CliError("found neither a NixOS system nor a Nix profile")
    info = path_info(nix, roots, "-r")
    if info is None:
        raise CliError(f"nix failed: {nix.path_info_error}", EXIT_NO_NIX)
    apps, environments, launchers = find_installed_apps(info)
    users = compute_savings(info, roots, apps, environments)

    def size_of(app):
        return sum(info[path].size for path in app.freed)

    min_size = args.min_size * 1024**2
    if args.names:
        known = {name for app in apps for name in (app.name, *app.desktop_ids)}
        missing = [name for name in args.names if name not in known]
        if missing:
            raise CliError(
                f"no such app with a menu entry: {', '.join(missing)}", EXIT_NO_SUCH_APP
            )
        shown = [app for app in apps if {app.name, *app.desktop_ids} & set(args.names)]
    else:
        shown = apps
    shown = sorted(shown, key=lambda app: (-size_of(app), app.name))
    candidates = [app for app in shown if args.names or size_of(app) >= min_size]
    look_up_attributes(nix, candidates)
    if args.check_cache and candidates:
        check_caches(nix, info, set().union(*(app.freed for app in candidates)))

    verdicts = {app.path: judge(app, info, min_size) for app in shown}
    if args.names:
        chosen = [app for app in shown if verdicts[app.path][0] != "needed"]
    else:
        chosen = [app for app in shown if verdicts[app.path][0] == "defer"]
    together = freed_together(info, users, {apps.index(app) for app in chosen})
    everything = freed_together(info, users, set(range(len(apps))))
    worth_it = bool(chosen) and together >= min_size
    config = config_block(chosen) if chosen and (worth_it or args.names) else None

    if args.json:
        print_json(
            {
                "apps": [
                    {
                        "name": app.name,
                        "storePath": app.path,
                        "desktopIds": [f"{name}.desktop" for name in app.desktop_ids],
                        "profiles": app.profiles,
                        "freedSize": size_of(app),
                        "verdict": verdicts[app.path][0],
                        "reason": verdicts[app.path][1],
                        "neededBy": app.needed_by,
                        "source": info[app.path].source,
                        "attr": app.attr,
                        "unfree": app.unfree if app.attr else None,
                    }
                    for app in shown
                ],
                "chosen": [app.name for app in chosen],
                "chosenFreedSize": together,
                "allFreedSize": everything,
                "installedSize": sum(item.size for item in info.values()),
                "deferredApps": len(launchers),
                "worthIt": worth_it,
                "config": config,
            }
        )
        return EXIT_OK

    if not apps:
        say("Found no installed app with a menu entry, so there is nothing to defer.")
        return EXIT_OK
    listed = shown if args.names or args.all else candidates
    if listed:
        print_table(
            ["NAME", "WOULD FREE", "ADVICE"],
            [
                [app.name, human_size(size_of(app)), verdicts[app.path][1]]
                for app in listed
            ],
        )
        say()
    if len(listed) < len(shown):
        say(
            f"{len(shown) - len(listed)} other app(s) would free less than "
            f"{args.min_size} MiB each, see: --all"
        )
    if len(chosen) > 1:
        what = "of these apps" if args.names else "large apps"
        say(
            f"Deferring {len(chosen)} {what} frees {human_size(together)} together, "
            "which includes libraries that only they share."
        )
    elif chosen:
        say(f"Deferring {chosen[0].name} frees {human_size(together)}.")
    if not args.names:
        say(
            f"All {len(apps)} apps with a menu entry: {human_size(everything)}, of "
            f"{human_size(sum(item.size for item in info.values()))} installed."
        )
    if not worth_it:
        say()
        say("Deferred Apps is not worth it here: it would free too little.")
    if chosen:
        say()
        say(
            "This command does not know how often you open an app. Defer only what you "
            "rarely open: the first launch waits for the download and takes the space again."
        )
    if config:
        say()
        say(
            "To defer, set up the module (https://github.com/WitteShadovv/deferred-apps), "
            "remove the app where it is installed now, and add:"
        )
        print()
        for line in config.split("\n"):
            say(f"  {line}")
        say()
        say(
            "The space is free after a rebuild, once old generations are deleted and "
            "nix-collect-garbage has run."
        )
    return EXIT_OK
