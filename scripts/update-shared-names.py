#!/usr/bin/env python3
"""Write lib/shared-names.json: names that several packages in nixpkgs have as pname.

A launcher for a package only knows its pname. lib/app-ids.json and
lib/desktop-entries.json can have another app under this name, or have the package only
under its attribute. For each of these names, this lists the attributes that the two
files know. Run it after the scripts that write them. It only evaluates nixpkgs.
"""

from __future__ import annotations

import collections
import json
import os
import pathlib
import subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
TARGET = ROOT / "lib/shared-names.json"
LISTS = [ROOT / "lib/app-ids.json", ROOT / "lib/desktop-entries.json"]
# The lists have the graphical app under this name, which is onionshare-gui in nixpkgs. The
# attribute is the command line tool.
OTHER_APP = frozenset(["onionshare"])
# attribute -> pname, homepage and description of all packages at the top level, of KDE's
# and of those that the lists have in other sets
PACKAGES = """
  let
    pkgs = import (builtins.getFlake (builtins.getEnv "FLAKE")).inputs.nixpkgs {
      system = "x86_64-linux";
      config = {
        allowAliases = false;
        allowBroken = true;
        allowUnfree = true;
        allowInsecurePredicate = _: true;
      };
    };
    inherit (pkgs) lib;
    known = lib.concatMap (file: lib.attrNames (lib.importJSON file)) (
      lib.splitString ":" (builtins.getEnv "LISTS")
    );
    about =
      attr:
      let
        package = lib.attrByPath (lib.splitString "." attr) null pkgs;
        value = lib.optionalAttrs (lib.isDerivation package) {
          pname = lib.getName package;
          homepage = lib.toLower (lib.removeSuffix "/" (toString (package.meta.homepage or "")));
          description = toString (package.meta.description or "");
        };
        result = builtins.tryEval (builtins.deepSeq value value);
      in
      if result.success then result.value else { };
  in
  lib.filterAttrs (_: value: value != { }) (
    lib.genAttrs (lib.unique (
      lib.attrNames pkgs ++ map (name: "kdePackages.${name}") (lib.attrNames pkgs.kdePackages) ++ known
    )) about
  )
"""


def is_same(first: dict[str, str], second: dict[str, str]) -> bool:
    """As getKnownName in package.nix."""
    return any(
        first[key] and first[key] == second[key] for key in ["homepage", "description"]
    )


def shared_names(packages: dict[str, dict], lists: list[dict]) -> dict[str, list[str]]:
    def look_up(found: dict, attr: str) -> object:
        """What the list has for an attribute. It has most apps of KDE only as `kate`."""
        last = attr.rpartition(".")[2]
        if attr in found or last in packages:
            return found.get(attr)
        return found.get(last)

    known = collections.defaultdict(list)
    for attr in sorted(packages.keys() - OTHER_APP):
        if any(look_up(found, attr) for found in lists):
            known[packages[attr]["pname"]].append(attr)

    shared = set()
    for name, attrs in known.items():
        for attr, package in packages.items():
            if package["pname"] != name or attr == name:
                continue
            # The list has something else for it, such as the Qt version of the app
            differs = attr in attrs and any(
                look_up(found, attr) not in (None, found.get(name)) for found in lists
            )
            # The list has another app
            wrong = any(name in found for found in lists) and not any(
                is_same(package, packages[other]) for other in attrs
            )
            if differs or wrong:
                shared.add(name)
    # The package with this name first
    return {
        name: sorted(known[name], key=lambda attr: (attr != name, attr))
        for name in sorted(shared)
    }


def main() -> None:
    result = subprocess.run(
        ["nix", "eval", "--impure", "--json", "--expr", PACKAGES],
        env=os.environ | {"FLAKE": str(ROOT), "LISTS": ":".join(map(str, LISTS))},
        check=True,
        stdout=subprocess.PIPE,
        text=True,
    )
    lists = [json.loads(path.read_text(encoding="utf-8")) for path in LISTS]
    names = shared_names(json.loads(result.stdout), lists)
    TARGET.write_text(json.dumps(names, indent=2) + "\n", encoding="utf-8")
    print(f"{len(names)} names in {TARGET.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
