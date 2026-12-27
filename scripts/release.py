#!/usr/bin/env python3
"""The release tarball and the files that name it. See "Releases" in CONTRIBUTING.md.

release.py prepare <version>  put the address and hash of the tarball in README.md
                              and move the changelog fragments into CHANGELOG.md
release.py check <version>    fail unless both files belong to the release
release.py tag <version>      print the tag, for example v0.4.0 for 0.4.0
release.py tarball <version>  write the tarball to dist/ and print its path.
                              This works without Nix.
"""

from __future__ import annotations

import pathlib
import re
import subprocess
import sys
import tempfile

import changelog

ROOT = changelog.ROOT
README = ROOT / "README.md"
VERSION = re.compile(r"v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?")
MARKER = "<!-- {} MANAGED RELEASE TARBALL EXAMPLE: {} -->"
PAIR = re.compile(r'    url = "[^"]*";\n    sha256 = "[^"]*";')
# The README shows the hash of the tarball, so it cannot be in it. The changelog
# is written after the hash too. GitHub's own source archives have them.
FILES = [
    ".",
    ":(exclude)README.md",
    ":(exclude)CHANGELOG.md",
    ":(exclude)changelog.d",
]


def run(*command: str) -> str:
    result = subprocess.run(command, stdout=subprocess.PIPE, text=True, check=False)
    if result.returncode:
        # The command has printed the reason
        raise SystemExit(result.returncode)
    return result.stdout.rstrip("\n")


def git(*args: str) -> str:
    return run("git", "-C", str(ROOT), *args)


def tag_of(version: str) -> str:
    tag = f"v{version.removeprefix('v')}"
    if not VERSION.fullmatch(tag):
        raise SystemExit(f"not a release version (such as 0.4.0 or v0.4.0-rc.1): {tag}")
    return tag


def tarball(tag: str) -> pathlib.Path:
    path = ROOT / "dist" / f"deferred-apps-{tag}.tar.gz"
    path.parent.mkdir(exist_ok=True)
    unfinished = path.with_name(f"{path.name}.tmp")
    # The compression built into Git can give other bytes than gzip
    gzip = ["-c", "tar.tar.gz.command=gzip -n"]
    options = ["--format=tar.gz", f"--prefix=deferred-apps-{tag}/"]
    git(*gzip, "archive", *options, f"--output={unfinished}", "HEAD", "--", *FILES)
    unfinished.replace(path)
    return path


def hash_of(path: pathlib.Path, tag: str) -> str:
    """The hash that fetchTarball expects."""
    with tempfile.TemporaryDirectory() as directory:
        run("tar", "-xzf", str(path), "-C", directory)
        source = f"{directory}/deferred-apps-{tag}"
        return run("nix", "hash", "path", "--type", "sha256", "--base32", source)


def updated_readme(tag: str, nix_hash: str) -> str:
    content = README.read_text(encoding="utf-8")
    address = "https://github.com/WitteShadovv/deferred-apps/releases/download"
    pair = (
        f'    url = "{address}/{tag}/deferred-apps-{tag}.tar.gz";\n'
        f'    sha256 = "{nix_hash}";'
    )
    for name in ["nixos", "home-manager"]:
        start = content.find(MARKER.format("BEGIN", name))
        end = content.find(MARKER.format("END", name))
        if start == -1 or end == -1:
            raise SystemExit(f"Missing managed README markers for {name}")
        if end <= start:
            raise SystemExit(f"Invalid managed README marker order for {name}")
        # Only the address and the hash, the rest of the example is edited by hand
        block, count = PAIR.subn(lambda _: pair, content[start:end])
        if count != 1:
            raise SystemExit(f"Expected one url and sha256 in the README block {name}")
        content = content[:start] + block + content[end:]
    return content


def refuse_unreleased_notes(tag: str) -> None:
    """The documentation is edited by hand. A candidate is not the release."""
    if "-" in tag:
        return
    note = f"{re.escape(tag)}[^.]{{0,40}}not released yet"
    search = ["git", "-C", str(ROOT), "grep", "-nE", note, "HEAD", "--"]
    if subprocess.run(search, stdout=sys.stderr, check=False).returncode == 0:
        raise SystemExit(
            f"These places say that {tag} is not released yet. Edit them first."
        )


def prepare(tag: str) -> None:
    if git("tag", "--list", tag):
        raise SystemExit(f"{tag} is released already: the tag exists")
    # The hash is that of the commit
    changes = git("status", "--porcelain", "--", *FILES)
    if changes:
        raise SystemExit(
            f"Commit these changes first, or the hash does not cover them:\n{changes}"
        )
    refuse_unreleased_notes(tag)
    path = tarball(tag)
    nix_hash = hash_of(path, tag)
    # First, because it changes nothing if there is nothing to release
    changelog.release(tag)
    README.write_text(updated_readme(tag, nix_hash), encoding="utf-8")
    print(f"Updated README release snippets to {tag} / {nix_hash}")
    verify("Prepared", tag, path, nix_hash)


def check(tag: str) -> None:
    refuse_unreleased_notes(tag)
    path = tarball(tag)
    verify("Verified", tag, path, hash_of(path, tag))


def verify(result: str, tag: str, path: pathlib.Path, nix_hash: str) -> None:
    if README.read_text(encoding="utf-8") != updated_readme(tag, nix_hash):
        raise SystemExit(f"README release snippets do not match {tag} / {nix_hash}")
    print(f"README release snippets already match {tag} / {nix_hash}")
    changelog.released(tag)
    print(f"{result} release {tag}\nTarball: {path}\nNix sha256: {nix_hash}")


def main(args: list[str]) -> None:
    match args:
        case ["prepare", version]:
            prepare(tag_of(version))
        case ["check", version]:
            check(tag_of(version))
        case ["tag", version]:
            print(tag_of(version))
        case ["tarball", version]:
            print(tarball(tag_of(version)))
        case _:
            raise SystemExit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
