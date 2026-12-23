"""Builder: check a flatnix wrapper and write down how to start the app.

Runs in the Nix build sandbox (see flatnix-launch.nix). The build fails unless
flatnix really sandboxes the program. The rules are those of `flatnix run`
(launcher/src/imperative.rs, sandboxed_app_id and find_program): the manifest
says "wrapped", a group that is not passed through holds the program and has an
app ID, and bin/<program> resolves inside the wrapper.

One difference: `flatnix run` looks for bin/<program> only in the output with the
manifest. This also accepts it in another output of the same wrapper, for
packages with a separate `bin` output.

Output:
  terminal  the program for terminal launches: flatnix's bin/<program>
  desktop   the command for desktop launches: the Exec line of the desktop
            entry flatnix generated, NUL-separated. Each word starts with a tag:
              =text   a literal word
              U F u f all or the first argument, as URI (u) or path (f)
              ~u text  a word with \\x01 where the first argument goes (~f: path)
  app-id    for messages

Without a desktop entry for the program there is no `desktop` file.
"""

import json
import os
import re
import sys

APP_ID = re.compile(
    r"[A-Za-z_-][A-Za-z0-9_-]*(\.[A-Za-z_-][A-Za-z0-9_-]*)+\Z", re.ASCII
)
MANIFEST = "nix-support/flatnix-manifest.json"


class Refused(Exception):
    pass


def sandboxed_group(manifest, program):
    if manifest.get("decision") != "wrapped":
        raise Refused(
            f"flatnix does not sandbox this package ({manifest.get('reason')})"
        )
    for group in manifest.get("groups") or []:
        if program not in (group.get("bins") or []):
            continue
        if group.get("passthrough") is not None:
            raise Refused(
                f"flatnix leaves {program} unsandboxed ({group['passthrough']})"
            )
        app_id = group.get("appId")
        if not isinstance(app_id, str) or len(app_id) > 255 or not APP_ID.match(app_id):
            raise Refused(f"the sandbox of {program} has no app ID")
        return group
    raise Refused(f"no sandbox of this package holds the program {program}")


def inside(path, outputs):
    real = os.path.realpath(path)
    return os.path.isfile(real) and any(real.startswith(o + "/") for o in outputs)


def find_program(outputs, program):
    """(output with the manifest, group, path of the program)"""
    for out in outputs:
        try:
            with open(os.path.join(out, MANIFEST), encoding="utf-8") as f:
                manifest = json.load(f)
        except FileNotFoundError:
            continue
        except ValueError as e:
            raise Refused(f"unreadable manifest: {e}") from e
        if not inside(os.path.join(out, MANIFEST), outputs):
            raise Refused(
                "the manifest is not flatnix's: flatnix passed the package through"
            )
        group = sandboxed_group(manifest, program)
        # The program can be in another output than the manifest
        for o in [out, *outputs]:
            path = os.path.join(o, "bin", program)
            if inside(path, outputs):
                return out, group, path
        raise Refused(f"bin/{program} does not exist or leads out of the wrapper")
    raise Refused("there is no flatnix manifest: flatnix passed the package through")


# --- desktop entries -------------------------------------------------------


def desktop_entry(path):
    """The keys of [Desktop Entry]"""
    keys, group = {}, None
    with open(path, encoding="utf-8", errors="surrogateescape") as f:
        for line in f:
            line = line.rstrip("\n")
            if line.startswith("["):
                group = line.strip()
            elif (
                group == "[Desktop Entry]" and "=" in line and not line.startswith("#")
            ):
                key, value = line.split("=", 1)
                keys.setdefault(key.strip(), value.strip())
    return keys


def unescape(value):
    """Escapes that apply to every string value"""
    table = {"s": " ", "n": "\n", "t": "\t", "r": "\r", "\\": "\\"}
    return re.sub(r"\\(.)", lambda m: table.get(m[1], m[0]), value)


def split_exec(value):
    """Words of an Exec line: separated by spaces, optionally in double quotes"""
    words, word, quoted = [], None, False
    chars = iter(unescape(value))
    for c in chars:
        if quoted:
            if c == '"':
                quoted = False
            elif c == "\\":
                word += next(chars, "")
            else:
                word += c
        elif c == '"':
            quoted, word = True, word or ""
        elif c in " \t":
            if word is not None:
                words.append(word)
                word = None
        else:
            word = (word or "") + c
    if quoted:
        raise Refused(f"cannot parse Exec={value}")
    if word is not None:
        words.append(word)
    return words


def tagged(words, entry, path):
    """Resolve field codes, see the module docstring"""
    result = []
    for word in words:
        if word in ("%u", "%U", "%f", "%F"):
            result.append(word[1])
            continue
        if word == "%i":
            if entry.get("Icon"):
                result += ["=--icon", "=" + unescape(entry["Icon"])]
            continue
        argument = None

        def expand(m):
            nonlocal argument
            code = m[1]
            if code == "%":
                return "%"
            if code == "c":
                return unescape(entry.get("Name", ""))
            if code == "k":
                return path
            if code in "uUfF" and argument is None:
                argument = code.lower()
                return "\x01"
            return ""  # deprecated or unknown

        text = re.sub(r"%(.)", expand, word)
        if argument:
            result.append(f"~{argument}{text}")
        elif text or not word:
            result.append("=" + text)
    return result


def program_of(words):
    """The program after `--`, also behind an `env` prefix"""
    rest = words[words.index("--") + 1 :]
    if rest and os.path.basename(rest[0]) == "env":
        rest = rest[1:]
        while rest and ("=" in rest[0] or rest[0].startswith("-")):
            rest = rest[1:]
    return rest[0] if rest else ""


def desktop_command(out, outputs, group, program, launcher, desktop_id):
    profile = os.path.join(out, group["profile"])
    candidates = []
    for name in group.get("desktopFiles") or []:
        path = os.path.join(out, "share/applications", name)
        if not inside(path, outputs):
            continue
        entry = desktop_entry(path)
        words = split_exec(entry.get("Exec", ""))
        # flatnix's own command and this very sandbox, nothing else
        if words[:3] != [launcher, "--profile", profile] or "--" not in words:
            continue
        if "--file-forwarding" not in words[3 : words.index("--")]:
            continue
        candidates.append((name, path, entry, words))

    if desktop_id:
        candidates = [c for c in candidates if c[0] == desktop_id]
        if not candidates:
            raise Refused(f"the sandbox of {program} has no desktop entry {desktop_id}")
    else:
        # An entry that starts another program is used only if there is no choice
        same = [c for c in candidates if os.path.basename(program_of(c[3])) == program]
        candidates = same or (candidates if len(candidates) == 1 else [])
    if not candidates:
        return None

    def rank(c):
        name, _, entry, words = c
        return (
            entry.get("NoDisplay", "").lower() == "true",
            name != group["appId"] + ".desktop",
            # "office %U" before "office --writer %U"
            len(words),
            name,
        )

    _, path, entry, words = min(candidates, key=rank)
    return tagged(words, entry, path)


def main():
    env = os.environ
    outputs = env["wrapperOutputs"].split()
    program = env["exe"]
    try:
        out, group, path = find_program(outputs, program)
        desktop = desktop_command(
            out, outputs, group, program, env["launcher"], env.get("desktopId")
        )
    except Refused as e:
        print(f"deferred-apps: refusing to start {program}: {e}", file=sys.stderr)
        return 1

    result = env["out"]
    os.mkdir(result)
    files = {"terminal": path, "app-id": group["appId"]}
    if desktop:
        files["desktop"] = "".join(word + "\0" for word in desktop)
    for name, text in files.items():
        with open(
            os.path.join(result, name), "w", encoding="utf-8", errors="surrogateescape"
        ) as f:
            f.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
