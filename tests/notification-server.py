# Stand-in for the notification server of a desktop, for tests/wrapper/harness.nix.
#
# Appends what it is asked to do to the file $NOTIFICATIONS:
#   notify <id> replaces=<id> urgency=<n> timeout=<ms> transient=<bool> actions=<list> <title> | <text>
#   close <id>
# The test plays the user with the methods Click(id, action) and Dismiss(id).
#
# NO_ACTIONS=1   the server does not support buttons
# TOKEN=...      the activation token of a click

import asyncio
import os

from dbus_next.aio import MessageBus
from dbus_next.service import ServiceInterface, method, signal

# The annotations are D-Bus types
# ruff: noqa: F821


def log(line: str) -> None:
    with open(os.environ["NOTIFICATIONS"], "a") as file:
        file.write(line.replace("\n", " ") + "\n")


class Server(ServiceInterface):
    def __init__(self) -> None:
        super().__init__("org.freedesktop.Notifications")
        self.last_id = 0

    @method()
    def GetCapabilities(self) -> "as":
        return ["body"] if os.environ.get("NO_ACTIONS") else ["body", "actions"]

    @method()
    def GetServerInformation(self) -> "ssss":
        return ["stand-in", "test", "1", "1.2"]

    @method()
    def Notify(
        self,
        app: "s",
        replaces: "u",
        icon: "s",
        title: "s",
        body: "s",
        actions: "as",
        hints: "a{sv}",
        timeout: "i",
    ) -> "u":
        if not replaces:
            self.last_id += 1
        shown = replaces or self.last_id
        values = {key: hint.value for key, hint in hints.items()}
        log(
            f"notify {shown} replaces={replaces} urgency={values.get('urgency')} "
            f"timeout={timeout} transient={values.get('transient', False)} "
            f"actions={','.join(actions)} {title} | {body}"
        )
        return shown

    @method()
    def CloseNotification(self, shown: "u"):
        log(f"close {shown}")
        self.NotificationClosed(shown, 3)

    @method()
    def Click(self, shown: "u", action: "s"):
        if token := os.environ.get("TOKEN"):
            self.ActivationToken(shown, token)
        self.ActionInvoked(shown, action)

    @method()
    def Dismiss(self, shown: "u"):
        self.NotificationClosed(shown, 2)

    @signal()
    def NotificationClosed(self, shown, reason) -> "uu":
        return [shown, reason]

    @signal()
    def ActionInvoked(self, shown, action) -> "us":
        return [shown, action]

    @signal()
    def ActivationToken(self, shown, token) -> "us":
        return [shown, token]


async def main() -> None:
    bus = await MessageBus().connect()
    bus.export("/org/freedesktop/Notifications", Server())
    await bus.request_name("org.freedesktop.Notifications")
    log("ready")
    await bus.wait_for_disconnect()


asyncio.run(main())
