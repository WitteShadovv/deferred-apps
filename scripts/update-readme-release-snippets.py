#!/usr/bin/env python3

from __future__ import annotations

import argparse
import pathlib
import subprocess
import sys

START_MARKER_TEMPLATE = "<!-- BEGIN MANAGED RELEASE TARBALL EXAMPLE: {name} -->"
END_MARKER_TEMPLATE = "<!-- END MANAGED RELEASE TARBALL EXAMPLE: {name} -->"


def release_metadata(scripts_dir: pathlib.Path, version: str, field: str) -> str:
    script_path = scripts_dir / "release-metadata.sh"
    result = subprocess.run(
        [str(script_path), "--version", version, "--field", field],
        check=True,
        capture_output=True,
        text=True,
    )
    return result.stdout.strip()


def normalize_tag(version: str) -> str:
    return release_metadata(pathlib.Path(__file__).resolve().parent, version, "tag")


def compute_nix_hash(scripts_dir: pathlib.Path, tarball: pathlib.Path) -> str:
    script_path = scripts_dir / "compute-release-nix-hash.sh"
    result = subprocess.run(
        [str(script_path), "--tarball", str(tarball)],
        check=True,
        capture_output=True,
        text=True,
    )
    return result.stdout.strip()


def build_expected_pair(tag: str, nix_hash: str) -> str:
    scripts_dir = pathlib.Path(__file__).resolve().parent
    asset_url = release_metadata(scripts_dir, tag, "asset-url")
    return f'    url = "{asset_url}";\n    sha256 = "{nix_hash}";'


def build_example(import_path: str, replacement: str) -> str:
    return "\n".join(
        [
            "```nix",
            "{ pkgs, ... }:",
            "",
            "let",
            "  deferred-apps = import (fetchTarball {",
            replacement,
            "  });",
            "in {",
            f"  imports = [ deferred-apps.{import_path} ];",
            "  programs.deferredApps = {",
            "    enable = true;",
            "    packages = with pkgs; [ blender obs-studio gimp ];",
            "    iconTheme.enable = false;",
            "  };",
            "}",
            "```",
        ]
    )


def replace_managed_block(content: str, name: str, replacement: str) -> str:
    start_marker = START_MARKER_TEMPLATE.format(name=name)
    end_marker = END_MARKER_TEMPLATE.format(name=name)

    start_index = content.find(start_marker)
    end_index = content.find(end_marker)
    if start_index == -1 or end_index == -1:
        raise ValueError(f"Missing managed README markers for {name}")
    if end_index <= start_index:
        raise ValueError(f"Invalid managed README marker order for {name}")

    block_start = start_index + len(start_marker)
    updated_block = f"\n{replacement}\n"
    return content[:block_start] + updated_block + content[end_index:]


def update_readme(content: str, replacement: str) -> str:
    updated = replace_managed_block(
        content,
        "nixos",
        build_example("nixosModules.default", replacement),
    )
    return replace_managed_block(
        updated,
        "home-manager",
        build_example("homeManagerModules.default", replacement),
    )


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Update or verify README fetchTarball release snippets."
    )
    parser.add_argument(
        "--version", required=True, help="Release version, with or without v prefix"
    )
    parser.add_argument(
        "--tarball", required=True, help="Path to release source tarball"
    )
    parser.add_argument("--readme", help="README path", default=None)
    parser.add_argument(
        "--check",
        action="store_true",
        help="Verify README already contains the expected release URL and hash",
    )
    args = parser.parse_args()

    scripts_dir = pathlib.Path(__file__).resolve().parent
    repo_root = scripts_dir.parent
    readme_path = (
        pathlib.Path(args.readme).resolve() if args.readme else repo_root / "README.md"
    )
    tarball_path = pathlib.Path(args.tarball).resolve()

    tag = normalize_tag(args.version)
    nix_hash = compute_nix_hash(scripts_dir, tarball_path)
    replacement = build_expected_pair(tag, nix_hash)

    content = readme_path.read_text(encoding="utf-8")
    try:
        updated_content = update_readme(content, replacement)
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 1

    if args.check:
        if content != updated_content:
            print(
                f"README release snippets do not match {tag} / {nix_hash}",
                file=sys.stderr,
            )
            return 1

        print(f"README release snippets already match {tag} / {nix_hash}")
        return 0

    if content != updated_content:
        readme_path.write_text(updated_content, encoding="utf-8")

    print(f"Updated README release snippets to {tag} / {nix_hash}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
