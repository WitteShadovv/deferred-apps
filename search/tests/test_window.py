"""Tests of window.py: what each state shows, on a display such as Xvfb.

test_open.py has the tests of the whole way with this window.
"""

import os
import shutil
import subprocess
import sys
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(HERE), str(HERE / "tests")]

import open as opener
import robot
import run
import test_open
from test_open import OUTPATH, PLAN, needs_window

import search

try:
    gui = opener.load_window()
    from gi.repository import Graphene
except OSError:
    gui = None

APP = {
    "attribute": "kdePackages.kdenlive",
    "name": "Kdenlive",
    "generic": "Video Editor",
    "description": "Edits videos",
    "icon": None,
    "unfree": False,
    "size_upto": 500_000_000,
    "state": "new",
    "needs_module": None,
    "limited": False,
}
# Markup, commands for the terminal, a change of the direction and no place for a break
HOSTILE = '<a href="x">b</a> &amp; \x1b[2J\x07 \u202egro.live\u2066 ' + "W" * 5000


@needs_window
class TextTest(unittest.TestCase):
    def facts(self, attribute="kdePackages.kdenlive", **changes):
        return dict(gui.facts(attribute, {**PLAN, **changes}))

    def test_facts(self):
        self.assertEqual(
            self.facts(),
            {
                "Download": "123 MB",
                "Space on disk": "456 MB",
                "Licence": "Open source",
                "Package": "kdePackages.kdenlive 26.1",
                "Website": "kdenlive.org",
                "Source": "nixpkgs abc123",
            },
        )

    def test_package_with_another_name(self):
        # Both names, because the attribute does not tell what starts
        found = self.facts("vscode", name="other-thing")["Package"]
        self.assertEqual(found, "other-thing 26.1\nvscode")

    def test_sizes(self):
        here = self.facts(download_bytes=0, unpacked_bytes=0)
        self.assertEqual(here["Download"], "Not needed")
        self.assertEqual(here["Space on disk"], "Already here")
        for unknown in (None, "7", -1, True):
            found = self.facts(download_bytes=unknown, unpacked_bytes=unknown)
            self.assertEqual(found["Download"], "Size unknown")
            self.assertEqual(found["Space on disk"], "Unknown")
        self.assertEqual(run.human_size(2_340_000_000), "2.3 GB")

    def test_button(self):
        self.assertEqual(gui.accept_label(PLAN), "Download and Start")
        self.assertEqual(gui.accept_label({**PLAN, "download_bytes": 0}), "Start")
        self.assertIn("download", gui.first_step(PLAN))
        self.assertNotIn("download", gui.first_step({**PLAN, "download_bytes": 0}))

    def test_unusual_homepages(self):
        for homepage in ("http://[evil", "ftp://a.org", "x", None, 7, ["x"]):
            with self.subTest(homepage):
                self.assertEqual(self.facts(homepage=homepage)["Website"], "Unknown")

    def test_source(self):
        for nixpkgs, text in (
            ("abcdef0123" * 4, "nixpkgs abcdef0"),
            (f"{'5q9z' * 8}-source", "nixpkgs 5q9z5q9"),
            ("/home/x", "nixpkgs /home/x"),
            ("flake:nixpkgs", "flake:nixpkgs"),
        ):
            self.assertEqual(self.facts(nixpkgs=nixpkgs)["Source"], text)

    def test_notes(self):
        self.assertEqual(gui.notes(PLAN), [])
        found = gui.notes({**PLAN, "will_build": True, "warning": "Not pinned."})
        self.assertIn("from the vendor", found[0])
        self.assertEqual(found[1:], ["Not pinned."])

    def test_sandbox_is_the_first_note(self):
        box = {"app_id": "org.kde.kdenlive", "tools_bytes": 0}
        found = gui.notes({**PLAN, "sandbox": box, "warning": "Not pinned."})
        self.assertIn("permissions of org.kde.kdenlive on Flathub", found[0])
        self.assertEqual(found[1:], ["Not pinned."])
        box = {"app_id": None, "tools_bytes": 20_000_000}
        (found,) = gui.notes({**PLAN, "sandbox": box})
        self.assertIn("without internet, sound or access to your files", found)
        self.assertIn("20 MB of build tools", found)

    def test_a_limited_app_still_shows_its_size(self):
        limited = {**APP, "limited": True}
        self.assertEqual(run.status_text(limited), "Limited in the sandbox")
        self.assertEqual(gui.first_facts(limited)[0], ("Download", "Up to 500 MB"))

    def test_setting_lines(self):
        text = "On NixOS, add:\n\na.b = true;\nc.d = true;\n\nThen run: x"
        self.assertEqual(gui.setting_lines(text), "a.b = true;\nc.d = true;")
        self.assertEqual(gui.setting_lines("Do it."), "Do it.")

    def test_environment_for_gtk(self):
        environment = {"GTK_THEME": "Adwaita:dark", "GDK_PIXBUF_MODULE_FILE": "/x"}
        self.assertEqual(gui.prepare_environment(environment), "Adwaita:dark")
        self.assertNotIn("GTK_THEME", environment)
        self.assertNotIn("GDK_PIXBUF_MODULE_FILE", environment)
        self.assertEqual(environment["GSK_RENDERER"], "cairo")
        chosen = {"GSK_RENDERER": "gl"}
        gui.prepare_environment(chosen)
        self.assertEqual(chosen["GSK_RENDERER"], "gl")
        self.assertNotIn("GDK_DISABLE", chosen)


@needs_window
class StateTest(unittest.TestCase):
    """The window on its own. `actions` notes what it reports."""

    def setUp(self):
        self.actions = mock.Mock()
        self.apps = [
            {**APP, "attribute": f"app{n}", "name": f"App {n}"} for n in range(30)
        ]
        change = mock.patch.object(search, "search", self.search)
        change.start()
        self.addCleanup(change.stop)
        change = mock.patch.object(search, "ready_attributes", set)
        change.start()
        self.addCleanup(change.stop)
        self.window = gui.Window(self.actions)
        self.window.watch_network = lambda: None
        self.addCleanup(self.window.destroy)

    def search(self, words, limit, ready):
        return [app for app in self.apps if words.lower() in app["name"].lower()]

    def wait(self, condition, seconds=20):
        """Let GTK work until this is true."""
        context = gui.GLib.MainContext.default()
        deadline = time.monotonic() + seconds
        while not condition():
            self.assertLess(time.monotonic(), deadline, "this took too long")
            if not context.iteration(False):
                time.sleep(0.005)

    def let_go(self, seconds):
        end = time.monotonic() + seconds
        self.wait(lambda: time.monotonic() > end)

    def list(self):
        self.window.show_search()
        self.window.appear()
        self.wait(self.window.get_mapped)

    def card(self, **changes):
        card = self.window.open_card({**APP, **changes})
        card.looking_up()
        self.window.appear()
        self.wait(self.window.get_mapped)
        return card

    def texts(self):
        return robot.Robot(mock.Mock(window=self.window, gui=gui), "").texts()

    def button(self, card, text):
        found = {robot.button_text(b): b for b in robot.children(card.buttons)}
        self.assertIn(text, found)
        return found[text]

    def press(self, card, text):
        self.wait(self.button(card, text).get_sensitive)
        self.button(card, text).emit("clicked")

    # The list

    def test_list(self):
        self.list()
        self.wait(lambda: len(self.window.page.rows) == 30)
        self.assertIn("Video Editor", self.texts())
        self.assertIn("Up to 500 MB", self.texts())
        self.assertIsInstance(self.window.get_focus(), gui.Gtk.Text)
        self.window.page.rows["app3"].emit("activated")
        self.actions.pick.assert_called_once_with("app3")

    def test_ready_apps_come_first(self):
        self.apps[7]["state"] = "ready"
        self.list()
        texts = self.texts()
        self.assertLess(texts.index("On This Computer"), texts.index("App 7"))
        self.assertLess(texts.index("App 7"), texts.index("All Apps"))
        self.assertIn("Ready", texts)

    def test_words(self):
        self.list()
        self.window.page.entry.set_text("app 12")
        self.wait(lambda: len(self.window.page.shown) == 1)
        self.assertNotIn("App 3", self.texts())
        self.window.page.entry.set_text("qqqq <b>")
        self.wait(lambda: "No App Found" in self.texts())
        self.window.escape()
        self.wait(lambda: len(self.window.page.shown) == 30)
        self.window.escape()
        self.actions.close.assert_called_once_with()

    def test_arrows_go_from_one_list_to_the_other(self):
        for number in (7, 9):
            self.apps[number]["state"] = "ready"
        self.list()
        rows, (here, others) = self.window.page.rows, self.window.page.lists
        down, up = gui.Gtk.DirectionType.DOWN, gui.Gtk.DirectionType.UP
        rows["app9"].grab_focus()
        self.assertTrue(here.emit("keynav-failed", down))
        self.assertIs(self.window.get_focus(), rows["app0"])
        self.assertTrue(others.emit("keynav-failed", up))
        self.assertIs(self.window.get_focus(), rows["app9"])
        self.assertTrue(here.emit("keynav-failed", up))
        self.assertIsInstance(self.window.get_focus(), gui.Gtk.Text)

    def test_typing_in_the_list_leaves_no_dead_focus(self):
        self.list()
        self.window.page.rows["app3"].grab_focus()
        self.window.page.entry.set_text("app 3")
        self.wait(lambda: len(self.window.page.shown) == 1)
        self.assertIsInstance(self.window.get_focus(), gui.Gtk.Text)
        # What was typed is not selected, or the next letter would replace it
        self.assertFalse(self.window.page.entry.get_selection_bounds())

    def test_list_that_cannot_be_read(self):
        for error in (OSError("gone"), KeyError("name")):
            with (
                self.subTest(error),
                mock.patch.object(search, "search", side_effect=error),
                mock.patch("sys.stderr"),
            ):
                self.list()
                self.assertIn("The List of Apps Could Not Be Read", self.texts())

    def test_mistakes_without_a_terminal(self):
        closed = mock.Mock()
        closed.write.side_effect = BrokenPipeError
        failed = mock.Mock()
        with (
            mock.patch("sys.stderr", closed),
            mock.patch.object(search, "search", side_effect=OSError("gone")),
        ):
            self.list()
            gui.Loop(failed).failed(OSError, OSError("x"), None)
        closed.write.assert_called()
        self.assertIn("The List of Apps Could Not Be Read", self.texts())
        failed.assert_called_once()

    def test_offline(self):
        self.list()
        banner = self.window.page.banner
        self.window.network = mock.Mock()
        self.window.network.get_network_available.return_value = False
        self.window.show_network()
        self.assertTrue(banner.get_revealed())
        self.assertIn("You are offline", banner.get_title())
        self.window.network.get_network_available.return_value = True
        self.window.show_network()
        self.assertFalse(banner.get_revealed())
        with mock.patch.dict(os.environ, {"DEFERRED_APPS_OFFLINE": "1"}):
            self.window.show_network()
        self.assertIn("turned off", banner.get_title())

    # The card

    def test_lookup(self):
        card = self.card()
        texts = self.texts()
        for text in ("Kdenlive", "Edits videos", "Up to 500 MB", "Looking the app up…"):
            self.assertIn(text, texts)
        self.let_go(1)
        self.assertFalse(self.button(card, "Download and Start").get_sensitive())

    def test_question(self):
        card = self.card()
        card.ask({**PLAN, "warning": "Not pinned."})
        # Right after it appears, a click was meant for something else
        self.assertFalse(self.button(card, "Download and Start").get_sensitive())
        self.press(card, "Download and Start")
        self.actions.accept.assert_called_once_with()
        for text in ("Free <video> editor & more", "456 MB", "Not pinned."):
            self.assertIn(text, self.texts())

    def test_no_button_has_the_focus(self):
        card = self.card()
        for state in (
            lambda: card.ask(PLAN),
            lambda: card.progress(3, "Downloading"),
            lambda: card.error("Bad.", "why"),
        ):
            state()
            self.let_go(0.8)
            self.assertIs(self.window.get_focus(), card.content)
            self.assertIsNone(self.window.get_default_widget())

    def test_progress(self):
        card = self.card()
        card.progress(None, "Starting the download…")
        card.progress(42, "Downloading 282 MB")
        self.assertIn("Downloading 282 MB · 42%", self.texts())
        self.assertAlmostEqual(card.bar.get_fraction(), 0.42)
        self.assertFalse(card.get_can_pop())
        self.window.escape()
        self.actions.close.assert_not_called()
        self.press(card, "Cancel")
        self.actions.cancel.assert_called_once_with()
        card.cancelling()
        self.assertIn("Cancelling…", self.texts())
        card.ask(PLAN)
        self.assertTrue(card.get_can_pop())

    def test_without_animations(self):
        settings = gui.Gtk.Settings.get_default()
        settings.props.gtk_enable_animations = False
        self.addCleanup(setattr, settings.props, "gtk_enable_animations", True)
        card = self.card()
        self.assertFalse(card.spinner.get_visible())
        card.progress(None, "Preparing")
        self.assertIsNone(card.pulse)
        self.assertIn("Preparing", self.texts())

    def test_reduced_motion(self):
        settings = gui.Gtk.Settings.get_default()
        self.assertTrue(gui.animations())
        if settings.find_property("gtk-interface-reduced-motion") is None:
            self.skipTest("this GTK does not have the setting")
        kinds = gui.Gtk.ReducedMotion
        settings.props.gtk_interface_reduced_motion = kinds.REDUCE
        self.addCleanup(
            setattr,
            settings.props,
            "gtk_interface_reduced_motion",
            kinds.NO_PREFERENCE,
        )
        self.assertFalse(gui.animations())

    def contrast(self, widget):
        """Of the text on its background, as WCAG counts it."""
        size = 4  # so that thin letters have a pixel without a smooth edge
        paintable = gui.Gtk.WidgetPaintable.new(self.window)
        area = widget.compute_bounds(self.window)[1]
        snapshot = gui.Gtk.Snapshot()
        snapshot.scale(size, size)
        paintable.snapshot(snapshot, self.window.get_width(), self.window.get_height())
        texture = self.window.get_renderer().render_texture(
            snapshot.to_node(),
            Graphene.Rect().init(
                *(size * n for n in (area.origin.x, area.origin.y)),
                *(size * n for n in (area.size.width, area.size.height)),
            ),
        )
        loader = gui.Gdk.TextureDownloader.new(texture)
        loader.set_format(gui.Gdk.MemoryFormat.R8G8B8)
        pixels = loader.download_bytes()[0].get_data()

        def light(rgb):
            parts = [value / 255 for value in rgb]
            parts = [
                p / 12.92 if p < 0.04 else ((p + 0.055) / 1.055) ** 2.4 for p in parts
            ]
            return sum(
                a * b for a, b in zip((0.2126, 0.7152, 0.0722), parts, strict=True)
            )

        found = [light(pixels[n : n + 3]) for n in range(0, len(pixels) - 2, 3)]
        return (max(found) + 0.05) / (min(found) + 0.05)

    def test_grey_texts_can_be_read(self):
        style = gui.Adw.StyleManager.get_default()
        self.addCleanup(style.set_color_scheme, gui.Adw.ColorScheme.DEFAULT)
        for scheme in ("FORCE_LIGHT", "FORCE_DARK"):
            style.set_color_scheme(getattr(gui.Adw.ColorScheme, scheme))
            self.list()
            self.let_go(0.5)
            with self.subTest(scheme, text="size"):
                self.assertGreater(
                    self.contrast(self.window.page.rows["app1"].status), 4.5
                )
            card = self.card()
            card.ask({**PLAN, "warning": "Not pinned."})
            self.let_go(0.5)
            with self.subTest(scheme, text="note"):
                self.assertGreater(self.contrast(card.notes.get_first_child()), 7)
            with self.subTest(scheme, text="description"):
                self.assertGreater(self.contrast(card.kind), 4.5)
            card.progress(3, "Downloading")
            self.let_go(0.1)
            with self.subTest(scheme, text="progress"):
                self.assertGreater(self.contrast(card.message), 4.5)

    def small(self, text=1):
        """A window of 360x640 with this size of the text."""
        settings = gui.Gtk.Settings.get_default()
        before = settings.props.gtk_xft_dpi
        self.addCleanup(setattr, settings.props, "gtk_xft_dpi", before)
        settings.props.gtk_xft_dpi = 96 * 1024 * text
        self.window.set_default_size(360, 640)
        card = self.card()
        card.ask(
            {
                **PLAN,
                "download_bytes": None,
                "unpacked_bytes": None,
                "will_build": True,
                "warning": "The version can change, because nixpkgs is not pinned.",
            }
        )
        self.let_go(0.5)
        return card

    def test_notes_are_there_before_the_button_works(self):
        card = self.small()
        bottom = card.buttons.compute_bounds(self.window)[1].origin.y
        area = card.notes.compute_bounds(self.window)[1]
        self.assertLess(area.origin.y + area.size.height, bottom)

    def test_words_stay_whole_on_small_windows(self):
        for text in (1, 1.25, 1.5, 2):
            card = self.small(text)
            for label in robot.visible(card.facts):
                if isinstance(label, gui.Gtk.Label):
                    words = label.get_text()
                    if " " not in words and "." not in words:
                        with self.subTest(words, text=text):
                            self.assertEqual(label.get_layout().get_line_count(), 1)

    def test_error(self):
        card = self.card()
        card.error(
            "There is no connection.", "\x1b]0;TITLE\x07the \x1b[31mlog\x1b[0m\nline 2"
        )
        self.assertIn("There is no connection.", self.texts())
        self.assertNotIn("…", self.texts())
        self.press(card, "Try Again")
        self.actions.retry.assert_called_once_with()
        self.press(card, "Details")
        self.wait(lambda: isinstance(self.window.get_focus(), gui.Gtk.TextView))
        buffer = self.window.get_focus().get_buffer()
        text = buffer.get_text(*buffer.get_bounds(), True)
        self.assertEqual(text, "the log\nline 2")

    def test_needed_setting(self):
        card = self.card()
        details = "Add this:\n\nprograms.x.enable = true;"
        card.error("Needs a change.", details, again=False, setting=True)
        self.assertIn(details, self.texts())
        self.press(card, "Copy")
        copied = []
        clipboard = self.window.get_clipboard()
        clipboard.read_text_async(
            None, lambda _, result: copied.append(clipboard.read_text_finish(result))
        )
        self.wait(lambda: copied)
        self.assertEqual(copied, ["programs.x.enable = true;"])
        # The next state is a normal card again
        card.looking_up()
        self.assertNotIn(details, self.texts())
        self.assertIn("Licence", self.texts())

    def test_back(self):
        self.list()
        card = self.card()
        self.wait(lambda: self.window.pages.get_visible_page() is card)
        self.assertFalse(self.window.direct)
        self.window.escape()
        self.wait(lambda: self.window.card is None)
        self.actions.leave.assert_called_once_with()
        self.assertIsInstance(self.window.get_focus(), gui.Gtk.Text)

    def test_card_without_a_list(self):
        self.card()
        self.assertTrue(self.window.direct)
        self.window.escape()
        self.actions.close.assert_called_once_with()
        self.assertFalse(self.window.get_visible())

    # Texts from outside

    def test_hostile_texts(self):
        self.apps[0] |= {"name": HOSTILE, "generic": HOSTILE}
        self.list()
        card = self.card(name=HOSTILE, description=HOSTILE)
        texts = ("name", "version", "description", "nixpkgs", "warning")
        plan = {**PLAN, **dict.fromkeys(texts, HOSTILE)}
        plan["homepage"] = f"https://{'very-long-' * 90}.org"
        for state in (
            lambda: card.ask(plan),
            lambda: card.progress(5, run.one_line(HOSTILE)),
            lambda: card.error(run.one_line(HOSTILE), HOSTILE),
            lambda: card.error(run.one_line(HOSTILE), HOSTILE, setting=True),
            lambda: self.window.pages.pop(),
        ):
            state()
            self.let_go(0.4)
            widgets = list(robot.visible(self.window))
            labels = [w for w in widgets if isinstance(w, gui.Gtk.Label)]
            shown = "".join(label.get_text() for label in labels)
            for character in "\x1b\x07\u202e\u2066":
                self.assertNotIn(character, shown)
            for label in labels:
                if "href" in label.get_label():
                    self.assertFalse(label.get_use_markup())
            # The window would grow over the edge of the screen
            least = self.window.measure(gui.Gtk.Orientation.HORIZONTAL, -1)[0]
            self.assertLessEqual(least, 360)

    # Icons

    def test_icons_of_apps(self):
        directory = os.environ.get("DEFERRED_APPS_SEARCH_ICONS")
        if not directory:
            self.skipTest("DEFERRED_APPS_SEARCH_ICONS is not set")
        path = os.path.join(directory, "gimp.svg")
        card = self.card(icon=path)
        image = card.content.get_first_child()
        self.assertEqual(image.get_gicon().get_file().get_path(), path)
        # Drawn for the screen, and not a small picture that was made larger
        theme = gui.Gtk.IconTheme.get_for_display(self.window.get_display())
        icon = theme.lookup_by_gicon(
            image.get_gicon(),
            gui.ICON_LARGE,
            2,
            gui.Gtk.TextDirection.LTR,
            gui.Gtk.IconLookupFlags.FORCE_REGULAR,
        )
        self.assertEqual(icon.get_intrinsic_width(), gui.ICON_LARGE)
        self.assertEqual(icon.get_file().get_path(), path)

    def test_icons_of_the_window_in_every_theme(self):
        if not gui.SHARED:
            self.skipTest("the directory with the icons is not set")
        theme = gui.Gtk.IconTheme.get_for_display(self.window.get_display())
        settings = gui.Gtk.Settings.get_default()
        before = settings.props.gtk_icon_theme_name
        self.addCleanup(setattr, settings.props, "gtk_icon_theme_name", before)
        settings.props.gtk_icon_theme_name = "a theme that does not exist"
        for name in (
            "deferred-apps-search",
            "deferred-apps-error",
            "deferred-apps-package",
            "system-search",
            "edit-clear",
            "go-previous",
            "window-close",
            "window-maximize",
            "window-minimize",
        ):
            with self.subTest(name):
                self.assertTrue(theme.has_icon(f"{name}-symbolic"))

    def test_moved_texts_leave_nothing_behind(self):
        screen = os.environ.get("DEFERRED_APPS_SEARCH_SCREEN")
        if not screen:
            self.skipTest("DEFERRED_APPS_SEARCH_SCREEN is not set")
        subprocess.run(["xdotool", "mousemove", "1279", "1023"], check=True)
        # The picture has to be the same after everything was drawn again
        code = (
            f"import sys; sys.path[:0] = [{str(HERE)!r}, {str(HERE / 'tests')!r}]\n"
            "import test_window as t\n"
            "case = t.StateTest()\ncase.setUp()\n"
            "case.window.set_default_size(560, 500)\n"
            # No scroll bar, and no caret that comes and goes
            "del case.apps[3:]\n"
            "t.gui.Gtk.Settings.get_default().props.gtk_cursor_blink = False\n"
            "case.list()\ncase.let_go(1)\n"
            "case.window.page.set_offline('You are offline.')\ncase.let_go(1.5)\n"
            f"screen = t.Path({screen!r})\nbefore = screen.read_bytes()\n"
            "case.window.disappear()\ncase.let_go(0.3)\n"
            "case.window.appear()\ncase.let_go(1.5)\n"
            "after = screen.read_bytes()\n"
            "print(len(set(after)), sum(a != b for a, b in zip(before, after)))\n"
        )
        done = subprocess.run(
            [sys.executable, "-c", code],
            check=False,
            env={**os.environ, "GDK_SCALE": "2"},
            capture_output=True,
            text=True,
            timeout=60,
        )
        self.assertEqual(done.returncode, 0, done.stderr)
        colours, different = map(int, done.stdout.split())
        self.assertGreater(colours, 20)  # there is a picture
        self.assertEqual(different, 0)

    # Screen readers

    def test_a_row_is_read_out_with_its_status(self):
        self.list()
        row = self.window.page.rows["app3"]
        # GTK ignores the name of a widget that has this relation
        self.assertFalse(
            gui.Gtk.test_accessible_has_relation(
                row, gui.Gtk.AccessibleRelation.LABELLED_BY
            )
        )
        self.assertTrue(
            gui.Gtk.test_accessible_has_property(row, gui.Gtk.AccessibleProperty.LABEL)
        )

    def test_the_question_is_read_out_with_its_notes(self):
        card = self.card()
        self.window.announce = mock.Mock()
        card.ask({**PLAN, "will_build": True, "warning": "Not pinned."})
        self.window.announce.assert_called_once_with(
            "Download and Start, 123 MB. The files come from the vendor and are prepared"
            " on this computer. Not pinned"
        )

    def test_no_crash_without_a_bus_for_screen_readers(self):
        code = (
            f"import sys; sys.path[:0] = [{str(HERE)!r}, {str(HERE / 'tests')!r}]\n"
            "import test_window as t\n"
            "case = t.StateTest()\ncase.setUp()\n"
            "case.card().ask(t.PLAN)\ncase.let_go(0.5)\n"
            "case.window.announce('x')\ncase.window.tell('x')\ncase.let_go(0.5)\n"
        )
        for backend in ("test", "none"):
            with self.subTest(backend):
                done = subprocess.run(
                    [sys.executable, "-c", code],
                    check=False,
                    env={**os.environ, "GTK_A11Y": backend},
                    capture_output=True,
                    text=True,
                    timeout=60,
                )
                self.assertEqual(done.returncode, 0, done.stderr)


@needs_window
@unittest.skipUnless(shutil.which("xdotool"), "no xdotool")
class KeyTest(test_open.Case):
    """Real keys, from the X server."""

    def focus(self):
        """Give the window the keyboard.

        X refuses this while the window is not on the screen yet, and the window of the
        test before can still be there. So look again until it has worked.
        """

        def xdotool(*arguments):
            command = ["xdotool", *arguments]
            done = subprocess.run(command, check=False, capture_output=True, text=True)
            return done.stdout.split()

        end = time.monotonic() + 30
        while time.monotonic() < end:
            window = xdotool("search", "--onlyvisible", "--name", "Get Apps")[-1:]
            if window and xdotool("getwindowfocus", "-f") == window:
                return
            if window:
                xdotool("windowfocus", *window)
            else:
                time.sleep(0.05)
        raise AssertionError("the window did not get the keyboard")

    def keys(self, *steps):
        """Press these in another thread: a delay, then arguments for xdotool."""

        def press():
            self.focus()
            for delay, *arguments in steps:
                time.sleep(delay)
                self.focus()
                subprocess.run(["xdotool", *arguments], check=False)

        thread = threading.Thread(target=press)
        thread.start()
        self.addCleanup(thread.join)

    def setUp(self):
        super().setUp()
        opener.Session.run = self.with_real_delay(opener.Session.run)
        # Only the keys do something here
        self.answers(list=None, question=None, error=None)
        self.program("run", {"event": "lookup"}, 0.3, PLAN, {"exit": 10})
        self.program("run-yes", PLAN, {"event": "starting"})

    def with_real_delay(self, original):
        def run_session(session):
            self.addCleanup(setattr, session.gui, "ARM_AFTER", 600)
            session.gui.after(10, setattr, session.gui, "ARM_AFTER", 600)
            return original(session)

        return run_session

    def test_the_enter_that_picks_an_app_does_not_accept_it(self):
        # A key that is held down, long after the button is there
        repeated = ["key", "--delay", "40", "--repeat", "75", "Return"]
        # Back to the list, clear the field, close
        escape = [1, "key", "Escape"]
        self.keys([0.5, *repeated], escape, escape, escape)
        self.assertEqual(self.pick("gimp"), 130)
        self.assertIn("question", self.windows())
        self.assertEqual(self.lines("runs"), [["gimp"]])

    def test_tab_and_enter_accept(self):
        self.keys([0.5, "key", "Return"], [2.5, "key", "Tab"], [0.2, "key", "Return"])
        self.assertEqual(self.pick("gimp"), 0)
        self.assertEqual(self.lines("runs"), [["gimp"], ["gimp", "--accept", OUTPATH]])

    def test_the_list_with_arrows(self):
        self.answers(list=None, question="close")
        self.keys([0.5, "key", "Down"], [0.2, "key", "Down"], [0.2, "key", "Return"])
        self.assertEqual(self.pick(), 130)
        # GIMP comes first, then Kdenlive
        self.assertEqual(self.lines("runs"), [["kdePackages.kdenlive"]])

    def test_typing_goes_to_the_field(self):
        self.answers(list=None, question="close")
        self.keys([0.5, "key", "Down"], [0.2, "type", "kden"], [0.5, "key", "Return"])
        self.assertEqual(self.pick(), 130)
        self.assertEqual(self.lines("runs"), [["kdePackages.kdenlive"]])


if __name__ == "__main__":
    unittest.main()
