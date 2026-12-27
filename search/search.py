"""Search in the hand-made index of apps.

Only reads index.json and the state files of accepted apps. Never calls Nix and
never uses the network.

    deferred-apps search [--json] [--limit N] [--] WORDS...
"""

import json
import os
import re
import sys
import unicodedata

import sandbox

INDEX = os.path.join(os.path.dirname(os.path.abspath(__file__)), "index.json")
# file-types.py writes it when the search is built
TYPES = os.path.join(os.path.dirname(INDEX), "types.json")
DEFAULT_LIMIT = 10
MAX_LIMIT = 100
MAX_QUERY = 200
MAX_WORDS = 8

# How much a match counts, by the field it is in
WEIGHTS = {"name": 10, "generic": 7, "keywords": 5, "categories": 3, "description": 2}

# How much of the weight a match gets, by its kind
EXACT, PREFIX, SHORTER, TYPO = 1.0, 0.8, 0.6, 0.5

# A ready app moves above apps that are at most this much better
READY = 1.3

# Results below this part of the best one are left out. A very good match, such as
# the name of an app, counts only as GOOD, so that similar apps stay.
CUTOFF, GOOD = 1 / 3, 15

STOPWORDS = frozenset(
    [
        "a",
        "an",
        "and",
        "app",
        "apps",
        "application",
        "ein",
        "eine",
        "for",
        "für",
        "in",
        "mit",
        "my",
        "of",
        "on",
        "or",
        "program",
        "programm",
        "software",
        "the",
        "to",
        "und",
        "von",
        "with",
        "zum",
    ]
)

# Said right after a name, as in "zoomapp"
ENDINGS = ("app", "apps", "download", "program", "programm")

_index = None
_types = None


def load_index():
    """The index: attribute -> entry."""
    global _index
    if _index is None:
        with open(INDEX, encoding="utf-8") as file:
            _index = json.load(file)["apps"]
    return _index


def load_types():
    """The apps that open a file: type -> attributes."""
    global _types
    if _types is None:
        with open(TYPES, encoding="utf-8") as file:
            _types = json.load(file)
    return _types


def fold(text):
    """Lower case, without accents."""
    if text.isascii():
        return text.lower()
    text = unicodedata.normalize("NFKD", text).casefold()
    return "".join(c for c in text if not unicodedata.combining(c))


def split(text):
    """The words of a text. "Xournal++" is "xournal", "e-mail" is "e", "mail"."""
    return re.findall(r"[^\W_]+", fold(text))


def distance(a, b, most):
    """Edits between two words, a swap of neighbours counts as one. Above `most`: most + 1."""
    if abs(len(a) - len(b)) > most:
        return most + 1
    before, row = None, list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        now = [i]
        for j, y in enumerate(b, 1):
            cost = min(row[j] + 1, now[j - 1] + 1, row[j - 1] + (x != y))
            if before and i > 1 and j > 1 and x == b[j - 2] and a[i - 2] == y:
                cost = min(cost, before[j - 2] + 1)
            now.append(cost)
        if min(now) > most:
            return most + 1
        before, row = row, now
    return row[-1]


def stem(word):
    """Without an English ending: "videos" and "video", "drawing" and "draw"."""
    for end in ("ing", "s"):
        if word.endswith(end) and len(word) - len(end) >= 3:
            return word[: -len(end)]
    return word


def is_start(start, rest, purposes, names):
    """Does a word of the query mean `start`, a word of the index that it begins with?

    `purposes` are the words that say what apps are for, as in "musikprogramm". A short
    part of a name says nothing, because WireGuard is not Wire. It is fine if the rest
    says what the app is, as in "zoomapp" or "kodiplayer".
    """
    if len(start) < 4:
        return False
    if len(start) >= 7 or start in purposes:
        return True
    return start in names and (rest in ENDINGS or rest in purposes)


def matches(word, vocabulary, purposes, names):
    """Which words of the index match a word of the query, and how well."""
    found = {}
    base = stem(word)
    for other in vocabulary:
        if other == word or stem(other) == base:
            found[other] = EXACT
        elif other.startswith(word):
            found[other] = PREFIX
        elif (
            word.startswith(other)
            and is_start(other, word[len(other) :], purposes, names)
            or len(base) >= 4
            and other.startswith(base)
        ):
            found[other] = SHORTER
    # Only a word that is not in the index at all can be a typo
    if not found and len(word) >= 4:
        most = 2 if len(word) >= 8 else 1
        for other in vocabulary:
            if len(other) >= 4 and distance(word, other, most) <= most:
                found[other] = TYPO
    return found


def prepare(entry):
    """The words of each field."""
    return {
        "name": split(entry["name"]),
        "generic": split(entry["generic"]),
        "keywords": split(" ".join(entry["keywords"] + entry["keywords_de"])),
        # AudioVideoEditing -> Audio Video Editing
        "categories": split(
            re.sub(r"(?<=[a-z])(?=[A-Z])", " ", " ".join(entry["categories"]))
        ),
        "description": split(entry["description"]),
    }


_prepared = None


def prepared(index):
    """The words of all apps. Remembered, for a process that searches many times."""
    global _prepared
    if _prepared is None or _prepared[0] is not index:
        fields = {attribute: prepare(entry) for attribute, entry in index.items()}
        parts = [part for words in fields.values() for part in words.values()]
        purposes = {
            word
            for words in fields.values()
            for word in words["generic"] + words["keywords"]
        }
        names = {word for words in fields.values() for word in words["name"]}
        vocabulary = {word for part in parts for word in part}
        _prepared = index, fields, vocabulary, purposes, names
    return _prepared[1:]


def whole_query(query, attribute, entry, fields, is_kind):
    """Points for the query as a whole: "vs code", "libre office", "video editor"."""
    joined = "".join(query)
    name = "".join(fields["name"])
    generic = "".join(fields["generic"])
    if joined == name:
        return 40
    # The attribute, for people who know nixpkgs: "vscode", "zoom-us"
    if (
        joined == "".join(split(attribute))
        or len(joined) >= 2
        and name.startswith(joined)
    ):
        return 20
    if len(joined) >= 6 and distance(joined, name, 1) <= 1:
        return 15
    # "chrome" is Google Chrome before it is a keyword of Chromium
    if not is_kind and set(query) <= set(fields["name"]):
        return 12
    if joined == generic:
        return 10
    keywords = entry["keywords"] + entry["keywords_de"]
    if joined in ("".join(split(keyword)) for keyword in keywords):
        return 8
    return 0


def rank(words, index, ready=frozenset()):
    """All matching attributes, best first."""
    query = split(words[:MAX_QUERY])
    query = ([w for w in query if w not in STOPWORDS] or query)[:MAX_WORDS]
    if not query:
        # Nothing to search for: what can start at once, then by name
        return sorted(index, key=lambda a: (a not in ready, fold(index[a]["name"]), a))

    fields, *known = prepared(index)
    found = {word: matches(word, *known) for word in query}
    # A word that no app has does not change what the others mean: "zen browser"
    asked, query = query, [word for word in query if found[word]] or query

    # A query like "browser" names a kind of app. Then it does not matter which of
    # them have the word in their name.
    is_kind = any(set(query) <= set(parts["generic"]) for parts in fields.values())
    weights = {**WEIGHTS, "name": WEIGHTS["generic"]} if is_kind else WEIGHTS

    scores = {}
    for attribute, parts in fields.items():
        score, hits = 0, 0
        for word in query:
            quality = found[word]
            best = max(
                (
                    weights[field] * quality.get(w, 0)
                    for field, part in parts.items()
                    for w in part
                ),
                default=0,
            )
            score += best
            hits += best > 0
        # All words for a name such as "free tube", where "tube" alone is unknown
        whole = whole_query(asked, attribute, index[attribute], parts, is_kind)
        if len(asked) > len(query) >= len(asked) / 2:
            part = whole_query(query, attribute, index[attribute], parts, is_kind)
            whole = max(whole, part)
        # At least half of the words, and a missing word costs more than its points
        if hits * 2 < len(asked) and not whole:
            continue
        scores[attribute] = score / len(query) * (hits / len(query)) ** 2 + whole
    least = CUTOFF * min(GOOD, max(scores.values(), default=0))
    scores = {
        attribute: score * READY if attribute in ready else score
        for attribute, score in scores.items()
        if score >= least
    }
    # Equally good: free apps first, they show their size and start more reliably
    return sorted(
        scores,
        key=lambda a: (
            -scores[a],
            a not in ready,
            index[a]["unfree"],
            fold(index[a]["name"]),
            a,
        ),
    )


def for_file(kinds, ready=frozenset()):
    """The apps that open a file, best first.

    `kinds` has the type of the file and then the more general ones, which only count if
    no app has the first.
    """
    index, types = load_index(), load_types()
    exact, general = kinds[:1], kinds[1:]
    found = set()
    for names in (exact, general):
        found = {a for name in names for a in types.get(name, ()) if a in index}
        if found:
            break

    def key(attribute):
        entry = index[attribute]
        categories = set(entry["categories"])
        return (
            attribute not in ready,
            # Browsers open nearly everything, and rarely as people want it
            "WebBrowser" in categories,
            entry["unfree"],
            # To look at a picture nobody needs an editor
            not categories & {"Viewer", "Player", "Archiving"},
            -entry.get("installs", 0),
            fold(entry["name"]),
            attribute,
        )

    return [result(attribute, ready) for attribute in sorted(found, key=key)]


def icon(attribute):
    directory = os.environ.get("DEFERRED_APPS_SEARCH_ICONS")
    if directory:
        for extension in ("svg", "png"):
            path = os.path.join(os.path.abspath(directory), f"{attribute}.{extension}")
            if os.path.isfile(path):
                return path
    return None


def search(words, limit=DEFAULT_LIMIT, ready=frozenset()):
    """The best results for the words, as in the output of `search --json`."""
    found = rank(words, load_index(), ready)
    return [result(attribute, ready) for attribute in found[: max(0, limit)]]


def result(attribute, ready=frozenset()):
    """What the results of a search tell about an app."""
    entry = load_index()[attribute]
    return {
        "attribute": attribute,
        "name": entry["name"],
        "generic": entry["generic"],
        "description": entry["description"],
        "icon": icon(attribute),
        "unfree": entry["unfree"],
        "size_upto": entry["size_upto"],
        "state": "ready" if attribute in ready else "new",
        "needs_module": entry["needs_module"],
        # Without the permissions of an app on Flathub it gets very few
        "limited": entry["app_id"] is None and sandbox.is_used(),
    }


def ready_attributes():
    """The accepted apps that are still on disk. Search works without them, too."""
    # Loading run.py takes longer than the search: skip it before the first app
    state = os.environ.get("XDG_STATE_HOME") or ""
    if not state.startswith("/"):  # like base_directory in run.py
        state = os.path.expanduser("~/.local/state")
    places = [os.path.join(state, "deferred-apps", "get")]
    if sandbox.is_used():
        places = sandbox.directories()
    if not any(map(os.path.isdir, places)):
        return set()
    try:
        import run

        return set(run.ready_attributes())
    except Exception as error:  # noqa: BLE001 - a broken state file must not break the search
        print(f"deferred-apps: cannot read the accepted apps: {error}", file=sys.stderr)
        return set()


def main(arguments):
    usage = "usage: deferred-apps search [--json] [--limit N] [--] WORDS..."
    limit, words, as_json = DEFAULT_LIMIT, [], False
    arguments = list(arguments)
    while arguments:
        argument = arguments.pop(0)
        if argument == "--":
            words += arguments
            break
        if argument == "--json":
            as_json = True
        elif argument == "--limit" or argument.startswith("--limit="):
            value = (
                argument[8:]
                if "=" in argument
                else (arguments.pop(0) if arguments else "")
            )
            if not re.fullmatch(r"[0-9]{1,9}", value):
                print(usage, file=sys.stderr)
                return 2
            limit = min(int(value), MAX_LIMIT)
        elif argument in ("-h", "--help"):
            print(usage)
            return 0
        else:
            words.append(argument)
    query = " ".join(words)
    results = search(query, limit, ready_attributes())
    blocked = "flatnix" if sandbox.is_blocked() else None
    if as_json:
        # ASCII only, so that it can be printed in every locale
        answer = {"version": 1, "query": query, "blocked": blocked, "results": results}
        print(json.dumps(answer))
    else:
        if not results and limit:
            print(
                f"No app found. The list has {len(load_index())} apps. Try other words.",
                file=sys.stderr,
            )
        elif results and blocked:
            print(
                "flatnix does not let picked apps start yet. Pick one to see the setting.",
                file=sys.stderr,
            )
        for result in results:
            print(f"{result['attribute']}\t{result['name']}\t{result['generic']}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
