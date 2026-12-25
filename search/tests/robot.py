"""Uses the window like a person: it reads what is there and presses buttons.

`install(opener, directory)` puts one into every window that open.py opens. It follows
the file `answers` in the directory, a JSON object with one action for each state:

    list      a field and results          pick ATTRIBUTE, type WORDS, enter, close
    lookup    a card without an answer     press BUTTON, back, escape, close
    question  Download and Start           (the same)
    progress  Cancel                       (the same)
    error     a message                    (the same)

"type gimp then enter" is two actions, and "wait 2" waits for two seconds. A list is for
the first time, the second time and so on. Without an action, a question is accepted, and a list or an error is closed. The file `windows` gets one
JSON object for each state: {"state": ..., "texts": [...], "focus": ...}.
"""

import json
import os
import time

DEFAULTS = {"question": "accept", "error": "close", "list": "close"}


def children(widget):
    child = widget.get_first_child()
    while child:
        yield child
        child = child.get_next_sibling()


def visible(widget):
    """The widget and everything in it that is not hidden."""
    if widget.get_visible() and widget.get_child_visible():
        yield widget
        for child in children(widget):
            yield from visible(child)


def button_text(button):
    child = button.get_child()
    return child.get_label() if hasattr(child, "get_label") else ""


class Robot:
    def __init__(self, session, directory):
        self.session = session
        self.window = session.window
        self.gui = session.gui
        self.directory = directory
        self.last = None
        self.count = {}
        self.waiting = []
        self.since = 0
        self.stop = None

    # What is there

    def state(self):
        card = self.window.card
        if not self.window.get_mapped():
            return None
        if card is None:
            return "list"
        if card.warning.get_visible() or card.code.get_visible():
            return "error"
        if card.busy:
            return "progress" if self.buttons() else "cancelling"
        if card.values is card.first_facts:
            return "lookup"
        button = card.buttons.get_first_child()
        # Off for a moment, see Card.arm()
        return "question" if button.get_sensitive() else self.last and self.last[0]

    def page(self):
        return self.window.card or self.window.page

    def texts(self):
        gtk = self.gui.Gtk
        found = [w for w in visible(self.page()) if isinstance(w, gtk.Label)]
        return [label.get_text() for label in found if label.get_text()]

    def buttons(self):
        return {button_text(b): b for b in children(self.window.card.buttons)}

    # What it does

    def act(self, action):
        action, _, argument = action.partition(" ")
        if action == "press":
            button = self.buttons().get(argument)
            if button is None or not button.get_sensitive():
                return False
            button.emit("clicked")
        elif action == "accept":
            next(iter(self.buttons().values())).emit("clicked")
        elif action == "pick":
            if argument not in self.window.page.rows:
                return False
            self.window.page.rows[argument].emit("activated")
        elif action == "type":
            self.window.page.entry.set_text(argument)
        elif action == "enter":
            self.window.page.entry.emit("activate")
        elif action == "back":
            self.window.pages.pop()
        elif action == "escape":
            self.window.escape()
        elif action == "wait":
            return time.monotonic() - self.since >= float(argument)
        elif action == "close":
            self.window.close()
        else:
            raise ValueError(action)
        return True

    def answer(self, state):
        try:
            with open(os.path.join(self.directory, "answers")) as file:
                answer = json.load(file).get(state, DEFAULTS.get(state))
        except FileNotFoundError:
            answer = DEFAULTS.get(state)
        if isinstance(answer, list):
            answer = answer[min(self.count[state], len(answer)) - 1]
        return answer.split(" then ") if answer else []

    def look(self):
        """Notice a new state and what to do in it. Returns False if nothing is new."""
        state = self.state()
        key = state, self.texts() if state else None
        if not state or key == self.last:
            return False
        if self.last is None or state != self.last[0]:
            self.count[state] = self.count.get(state, 0) + 1
            self.waiting = self.answer(state)
            self.since = time.monotonic()
        self.last = key
        focus = type(self.window.get_focus()).__name__
        with open(os.path.join(self.directory, "windows"), "a") as log:
            seen = {"state": state, "texts": key[1], "focus": focus}
            log.write(json.dumps(seen) + "\n")
        return True

    def tick(self):
        if not self.look() and self.last and self.window.get_mapped() and self.waiting:
            action, *rest = self.waiting
            if self.act(action):
                self.waiting = rest
                # Now, because on a busy computer the same state can be back at the
                # next tick, such as a second error after "Try Again"
                self.look()
        self.stop = self.gui.after(20, self.tick)


def install(opener, directory):
    run = opener.Session.run

    def run_with_robot(session):
        session.gui.ARM_AFTER = 20
        robot = Robot(session, directory)
        robot.tick()
        try:
            return run(session)
        finally:
            robot.stop()

    opener.Session.run = run_with_robot
    return lambda: setattr(opener.Session, "run", run)
