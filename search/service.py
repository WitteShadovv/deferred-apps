"""The D-Bus service of the app search: results for the search of GNOME and for KRunner.

    main.py service [--idle SECONDS]

The bus starts it at the first search, and it ends when nobody has called it for a
while. It searches in its own process and shows no windows. A picked app goes to
`deferred-apps open`, which asks before the first download.

Both interfaces are on the same object:

  org.gnome.Shell.SearchProvider2   data/dbus-interfaces in GNOME Shell
  org.kde.krunner1                  src/data in KRunner

Rules for this file:
  - Anyone on the bus can call it. Only attributes from the index reach a command.
  - Searching starts no process and opens no connection.
"""

import os
import re
import struct
import subprocess
import sys
import time
from urllib.parse import quote

import run
import sandbox

import search

JEEPNEY = ""  # default.nix puts the directory with the D-Bus library here
if JEEPNEY:
    sys.path.append(JEEPNEY)

import jeepney
from jeepney.io.blocking import open_dbus_connection

NAME = "io.github.witteshadovv.DeferredApps.Search"
PATH = "/io/github/witteshadovv/DeferredApps/Search"
GNOME = "org.gnome.Shell.SearchProvider2"
KRUNNER = "org.kde.krunner1"

IDLE = 60.0  # seconds without a call, then the service ends
GRACE = 1.0  # seconds after the name is gone, for calls that are on their way
MESSAGE_MAX = 1024 * 1024  # bytes; a search term is short
TOKEN_MAX = 1000  # characters
MIN_LETTERS = 2

# GNOME shows five and "N more", which leads to LaunchSearch. KRunner shows all.
GNOME_RESULTS = 20
KRUNNER_RESULTS = 5
KRUNNER_LOWEST = 0  # QueryMatch::CategoryRelevance, below installed apps

# Interface -> method -> signature of the arguments and of the answer
INTERFACES = {
    GNOME: {
        "GetInitialResultSet": ("as", "as"),
        "GetSubsearchResultSet": ("asas", "as"),
        "GetResultMetas": ("as", "aa{sv}"),
        "ActivateResult": ("sasu", ""),
        "LaunchSearch": ("asu", ""),
    },
    KRUNNER: {
        "Teardown": ("", ""),
        "Config": ("", "a{sv}"),
        "Actions": ("", "a(sss)"),
        "SetActivationToken": ("s", ""),
        "Run": ("ss", ""),
        "Match": ("s", "a(sssida{sv})"),
    },
    "org.freedesktop.DBus.Peer": {"Ping": ("", "")},
    "org.freedesktop.DBus.Introspectable": {"Introspect": ("", "s")},
}


class CallError(Exception):
    """The answer to a call that is wrong."""

    def __init__(self, name, message):
        super().__init__(message)
        self.name = f"org.freedesktop.DBus.Error.{name}"


# ----------------------------------------------------------------------------
# Results
# ----------------------------------------------------------------------------


def find(terms, limit):
    """The best apps for some search terms. A single letter finds nothing."""
    # Search uses only the start of a query, so the rest need not be copied
    words = " ".join(term[: search.MAX_QUERY] for term in terms[: search.MAX_QUERY])
    if len("".join(search.split(words[: search.MAX_QUERY]))) < MIN_LETTERS:
        return []
    return search.search(words, limit, search.ready_attributes())


def subtitle(app, blocked):
    # The status comes first, because long rows are cut at the end
    status = "Cannot start with flatnix" if blocked else run.status_text(app)
    about = app["generic"] or app["description"]
    return " · ".join(filter(None, (status, about)))


def known(attribute):
    """The attribute, if it is in the index."""
    if attribute not in search.load_index():
        raise CallError("InvalidArgs", "This app is not in the list of apps.")
    return attribute


# ----------------------------------------------------------------------------
# Commands
# ----------------------------------------------------------------------------


def command(*arguments):
    program = os.path.join(os.path.dirname(os.path.realpath(__file__)), "main.py")
    return [sys.executable, "-I", program, *arguments]


class Service:
    def __init__(self):
        self.children = []
        self.token = None

    def start(self, *arguments):
        """Start a command that outlives this process."""
        environment = {
            name: value
            for name, value in run.user_environment().items()
            if not name.startswith("DBUS_STARTER_")
        }
        # The app must not get a token that was meant for the service
        for name in ("XDG_ACTIVATION_TOKEN", "DESKTOP_STARTUP_ID"):
            environment.pop(name, None)
        if self.token:
            environment["XDG_ACTIVATION_TOKEN"] = self.token
        self.token = None
        self.children = [child for child in self.children if child.poll() is None]
        self.children.append(
            subprocess.Popen(
                command(*arguments),
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                env=environment,
                start_new_session=True,
            )
        )

    # GNOME

    def GetInitialResultSet(self, terms):
        return [app["attribute"] for app in find(terms, GNOME_RESULTS)]

    def GetSubsearchResultSet(self, _previous, terms):
        # Not only among the previous ones: they are cut, and a finished word can
        # match what its beginning did not
        return self.GetInitialResultSet(terms)

    def GetResultMetas(self, attributes):
        index = search.load_index()
        attributes = [a for a in dict.fromkeys(attributes) if a in index]
        ready = search.ready_attributes()
        blocked = sandbox.is_blocked()
        metas = []
        for app in (search.result(a, ready) for a in attributes):
            meta = {
                "id": ("s", app["attribute"]),
                "name": ("s", app["name"]),
                "description": ("s", subtitle(app, blocked)),
            }
            if app["icon"]:
                # What g_icon_serialize makes of a file
                meta["icon"] = ("(sv)", ("file", ("s", "file://" + quote(app["icon"]))))
            else:
                meta["icon"] = ("(sv)", ("themed", ("as", ["package-x-generic"])))
            metas.append(meta)
        return metas

    def ActivateResult(self, attribute, _terms, _time):
        self.start("open", known(attribute))

    def LaunchSearch(self, terms, _time):
        words = " ".join(term[: search.MAX_QUERY] for term in terms[: search.MAX_QUERY])
        self.start("open", "--search", "--", words[: search.MAX_QUERY])

    # KRunner

    def Teardown(self):
        # KRunner can call this before Run, so nothing may be forgotten here
        pass

    def Config(self):
        return {"MinLetterCount": ("i", MIN_LETTERS)}

    def Actions(self):
        return []

    def SetActivationToken(self, token):
        # It becomes an environment variable
        valid = len(token) <= TOKEN_MAX and re.fullmatch(r"[!-~]+", token)
        self.token = token if valid else None

    def Match(self, query):
        blocked = sandbox.is_blocked()
        return [
            (
                app["attribute"],
                app["name"],
                app["icon"] or "package-x-generic",
                KRUNNER_LOWEST,
                1.0 - place / 10,
                {
                    "subtext": ("s", subtitle(app, blocked)),
                    "actions": ("as", []),
                },
            )
            for place, app in enumerate(find([query], KRUNNER_RESULTS))
        ]

    def Run(self, attribute, action):
        if action:
            raise CallError("InvalidArgs", "There are no actions.")
        self.start("open", known(attribute))

    # For every service

    def Ping(self):
        pass

    def Introspect(self):
        return introspection()


def introspection():
    lines = ["<node>"]
    for interface, methods in INTERFACES.items():
        lines.append(f'  <interface name="{interface}">')
        for method, signatures in methods.items():
            lines.append(f'    <method name="{method}">')
            for direction, signature in zip(("in", "out"), signatures, strict=True):
                lines += [
                    f'      <arg type="{kind}" direction="{direction}"/>'
                    for kind in split_signature(signature)
                ]
            lines.append("    </method>")
        lines.append("  </interface>")
    return "\n".join([*lines, "</node>\n"])


def split_signature(signature):
    """The single types: "asas" is "as", "as"."""
    types, start, depth = [], 0, 0
    for end, character in enumerate(signature, 1):
        depth += (character in "({") - (character in ")}")
        if depth == 0 and character != "a":
            types.append(signature[start:end])
            start = end
    return types


# ----------------------------------------------------------------------------
# The bus
# ----------------------------------------------------------------------------


def answer(service, message):
    """The reply to a call: (signature, body)."""
    fields = message.header.fields
    path = fields.get(jeepney.HeaderFields.path)
    interface = fields.get(jeepney.HeaderFields.interface)
    member = fields.get(jeepney.HeaderFields.member)
    if path != PATH and interface != "org.freedesktop.DBus.Peer":
        raise CallError("UnknownObject", "There is no such object.")
    if interface is not None and interface not in INTERFACES:
        raise CallError("UnknownInterface", "There is no such interface.")
    for name in [interface] if interface else INTERFACES:
        if member in INTERFACES[name]:
            expected, returned = INTERFACES[name][member]
            break
    else:
        raise CallError("UnknownMethod", "There is no such method.")
    if fields.get(jeepney.HeaderFields.signature, "") != expected:
        raise CallError("InvalidArgs", f"The arguments must be: {expected or 'none'}")
    value = getattr(service, member)(*message.body)
    return (returned, (value,)) if returned else (None, ())


def reply_to(service, message):
    """Do what a call asks for. Returns the message to send."""
    try:
        signature, body = answer(service, message)
        return jeepney.new_method_return(message, signature, body)
    except CallError as error:
        name, text = error.name, str(error)
    except Exception as error:  # noqa: BLE001 - one call must not end the service
        print(f"deferred-apps: {error!r}", file=sys.stderr)
        name, text = "org.freedesktop.DBus.Error.Failed", "This did not work."
    return jeepney.new_error(message, name, "s", (text,))


def receive(connection, timeout):
    """The next message, or None after `timeout` seconds."""
    deadline = time.monotonic() + timeout
    parser = connection.parser
    while (message := parser.get_next_message()) is None:
        # Known as soon as the first bytes are here
        if parser.bytes_desired() > MESSAGE_MAX:
            raise ValueError("the message is too large")
        if not run.wait_for([connection.sock], max(0, deadline - time.monotonic())):
            return None
        data = connection.sock.recv(65536)
        if not data:
            raise ConnectionResetError("the bus has gone")
        parser.add_data(data)
    return message


def serve(connection, service, idle):
    """Answer calls until there are none for `idle` seconds."""
    bus = jeepney.message_bus
    # Its reply can come after the first calls, so it is read in the loop
    asked = next(connection.outgoing_serial)
    connection.send(bus.RequestName(NAME, 4), serial=asked)  # 4: do not wait for it
    released = False
    while True:
        message = receive(connection, GRACE if released else idle)
        if message is None:
            if released:
                return 0
            # From now on the bus starts a new service for new calls
            connection.send(bus.ReleaseName(NAME))
            released = True
            continue
        header = message.header
        if header.message_type is jeepney.MessageType.method_call:
            reply = reply_to(service, message)
            if not header.flags & jeepney.MessageFlag.no_reply_expected:
                connection.send(reply)
        elif header.fields.get(jeepney.HeaderFields.reply_serial) == asked and (
            header.message_type is jeepney.MessageType.error or message.body[0] != 1
        ):
            print("deferred-apps: the service is running already", file=sys.stderr)
            return 1


def main(arguments):
    idle = IDLE
    if len(arguments) == 2 and arguments[0] == "--idle":
        try:
            idle = float(arguments[1])
        except ValueError:
            arguments = ["?"]
    elif arguments:
        arguments = ["?"]
    if arguments == ["?"]:
        print("usage: main.py service [--idle SECONDS]", file=sys.stderr)
        return 2
    if not os.environ.get("DBUS_SESSION_BUS_ADDRESS"):
        print("deferred-apps: there is no session bus", file=sys.stderr)
        return 1
    try:
        with open_dbus_connection() as connection:
            return serve(connection, Service(), idle)
    except ConnectionError:
        return 0  # the session has ended
    except (AssertionError, LookupError, OSError, ValueError, struct.error) as error:
        # Also a message that makes no sense. The next call starts a new service.
        print(f"deferred-apps: {error}", file=sys.stderr)
        return 1
