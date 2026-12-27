"""The window of the app search, made with GTK 4 and libadwaita.

This file shows things and reports what the user does. It starts no process and
decides nothing, open.py does that. It uses these parts:

  Window(actions, words)    `actions` has the methods pick(attribute), accept(),
                            cancel(), retry(), leave(), close() and failed(), which
                            the window calls. With `files` and their `kinds` it first
                            lists the apps that open them.
  window.open_card(...)     the page of one app. The card then shows looking_up(),
                            ask(), progress() or error(), always in the same place.
  watch(), after()          call something when a descriptor has data, or later
  Loop()                    runs until quit()

Rules for this file:
  - All texts about apps come from outside. They are shown as plain text on one line
    of data, never as markup.
  - Icons of apps are files in the directory of the search. Nothing uses the network.
  - A key or click that came before the user could read a button must not press it.
    See Card.arm() and Card.rest_focus().
"""

import contextlib
import os
import re
import sys
import traceback
from urllib.parse import urlsplit

import run
from run import one_line

import search

PYGOBJECT = ""  # default.nix puts the directory with the Python library here
SHARED = ""  # and here the one with typelibs, settings schemas and symbolic icons
DCONF = ""  # and here the module that reads the settings of GNOME

TITLE = "Get Apps"
PROGRAM = "deferred-apps-search"  # the name of the desktop file, for the dock icon

ICON_SMALL, ICON_LARGE = 40, 96
UNKNOWN = "…"  # in the facts, until nixpkgs has been asked
NARROW = 460  # below this width a row shows the size under the name
TINY = 300  # and below this one the card does the same with its facts
PICK_RESULTS = 50
FIRST_ROWS = 12  # these are there at once, and the rest follows after the first picture
ARM_AFTER = 600  # milliseconds, longer than a double click


class WindowError(OSError):
    """There is no window, for example because the display does not answer."""


# ----------------------------------------------------------------------------
# GTK
# ----------------------------------------------------------------------------


def prepare_environment(environment):
    """What GTK needs. open.py keeps these changes away from the app."""
    if SHARED:
        environment["GI_TYPELIB_PATH"] = f"{SHARED}/typelibs"
        environment["GSETTINGS_SCHEMA_DIR"] = f"{SHARED}/schemas"
    if DCONF:
        modules = environment.get("GIO_EXTRA_MODULES")
        environment["GIO_EXTRA_MODULES"] = ":".join(filter(None, (DCONF, modules)))
    # A small window needs no graphics driver. It would be there later with one.
    if "GSK_RENDERER" not in environment:
        environment["GSK_RENDERER"] = "cairo"
        environment.setdefault("GDK_DISABLE", "gl,vulkan")
    # Both can belong to another version of GTK. A theme would also turn off the
    # styles of libadwaita.
    environment.pop("GDK_PIXBUF_MODULE_FILE", None)
    return environment.pop("GTK_THEME", "")


_theme = prepare_environment(os.environ)
if PYGOBJECT:
    sys.path.append(PYGOBJECT)

try:
    import gi
    from gi.repository import GLib, GLibUnix

    # Importing Gtk opens the display. The dock looks for a desktop file of this name.
    GLib.set_prgname(PROGRAM)
    GLib.set_application_name(TITLE)
    gi.require_version("Gtk", "4.0")
    gi.require_version("Adw", "1")
    from gi.repository import Adw, Gdk, Gio, Gtk, Pango
except (ImportError, ValueError) as error:
    raise WindowError(f"GTK could not be loaded: {error}") from None

STYLE = """
.card-page { padding: 12px 18px 24px 18px; }
.card-page > .icon { margin-bottom: 12px; }
.card-page > .kind { margin-top: 6px; }
.facts { margin-top: 24px; }
.facts > row { padding: 11px 14px; }
.notes { margin-top: 24px; padding: 11px 14px; }
.code { margin-top: 24px; padding: 14px; }
.actions { padding: 12px 18px 24px 18px; }
row .ready { color: var(--success-color); }
"""
# The grey of libadwaita is too light for small texts: 3.2 to 1 on white. This is 4.8 to 1.
READABLE = ":root { --dim-opacity: 70%; }"


def load_style():
    display = Gdk.Display.get_default()
    manager = Adw.StyleManager.get_default()
    provider = Gtk.CssProvider()

    def load(*_):
        # High contrast has a stronger grey of its own
        provider.load_from_string(
            STYLE if manager.get_high_contrast() else STYLE + READABLE
        )

    load()
    manager.connect("notify::high-contrast", load)
    Gtk.StyleContext.add_provider_for_display(
        display, provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
    )
    if SHARED:
        # Icon themes such as Breeze do not have all symbolic icons. These are used
        # for what is missing there.
        Gtk.IconTheme.get_for_display(display).add_search_path(f"{SHARED}/icons")
    screen = display.get_monitors().get_item(0)
    if (
        display.__gtype__.name == "GdkX11Display"
        and screen is not None
        and screen.get_scale_factor() > 1
    ):
        # Lines of text would start between two pixels here, and moved text would leave
        # some of its pixels behind (GTK 4.24 with cairo). Hinting of the letters stays
        # off, as GTK does it for this scale.
        settings = Gtk.Settings.get_for_display(display)
        settings.props.gtk_font_rendering = Gtk.FontRendering.MANUAL
        settings.props.gtk_hint_font_metrics = True
        settings.props.gtk_xft_hinting = 0
    if _theme.lower().endswith("dark"):
        manager.set_color_scheme(Adw.ColorScheme.PREFER_DARK)


class Loop:
    """The main loop. It also runs `on_failure` after an error in this program."""

    def __init__(self, on_failure):
        self.loop = GLib.MainLoop()
        self.on_failure = on_failure

    def run(self):
        before = sys.excepthook
        sys.excepthook = self.failed
        try:
            self.loop.run()
        finally:
            sys.excepthook = before

    def quit(self):
        self.loop.quit()

    def failed(self, kind, value, trace):
        # GTK goes on after an exception, and nobody would notice. The terminal for the
        # messages may be closed by now.
        with contextlib.suppress(OSError):
            traceback.print_exception(kind, value, trace)
        with contextlib.suppress(Exception):
            self.on_failure(value)


def after(milliseconds, function, *arguments):
    """Call this once. Returns a function that takes it back."""
    source = None

    def called():
        nonlocal source
        source = None
        function(*arguments)
        return GLib.SOURCE_REMOVE

    def cancel():
        nonlocal source
        if source is not None:
            GLib.source_remove(source)
            source = None

    source = GLib.timeout_add(milliseconds, called)
    return cancel


def watch(descriptor, function):
    """Call this while there is something to read. Returns a function that ends it.

    An exception ends it as well. It would be raised again and again.
    """
    events = GLib.IOCondition.IN | GLib.IOCondition.HUP | GLib.IOCondition.ERR
    source = None

    def ready(*_):
        nonlocal source
        going_on = False
        try:
            function()
            going_on = source is not None
        finally:
            if not going_on:
                source = None
        return going_on

    def cancel():
        nonlocal source
        if source is not None:
            GLib.source_remove(source)
            source = None

    source = GLibUnix.fd_add_full(GLib.PRIORITY_DEFAULT, descriptor, events, ready)
    return cancel


# ----------------------------------------------------------------------------
# Texts
# ----------------------------------------------------------------------------


def host(url):
    try:
        parts = urlsplit(str(url or ""))
        return parts.hostname if parts.scheme in ("http", "https") else None
    except ValueError:
        return None


def size(count):
    """A size that Nix has told, or None."""
    whole = isinstance(count, int) and not isinstance(count, bool)
    return run.human_size(count) if whole and count > 0 else None


def licence(app):
    return "Proprietary" if app.get("unfree") else "Open source"


def first_facts(app):
    """What the list of apps knows, before nixpkgs has been asked."""
    size_upto = size(app["size_upto"])
    return [
        ("Download", f"Up to {size_upto}" if size_upto else UNKNOWN),
        ("Space on disk", UNKNOWN),
        ("Licence", licence(app)),
        ("Package", one_line(app["attribute"], 60)),
        ("Website", UNKNOWN),
        ("Source", UNKNOWN),
    ]


def facts(attribute, plan):
    """What a download would bring. Everything here comes from nixpkgs."""
    here = plan.get("download_bytes") == 0
    download = "Not needed" if here else size(plan.get("download_bytes"))
    disk = "Already here" if here else size(plan.get("unpacked_bytes"))
    # Each part has its own limit, so that no part can push another one out
    name, version = (one_line(plan.get(key), 60) for key in ("name", "version"))
    if attribute.split(".")[-1] == name:
        package = " ".join(filter(None, (one_line(attribute, 60), version)))
    else:
        package = " ".join(filter(None, (name, version)))
        package += f"\n{one_line(attribute, 60)}"
    revision = one_line(plan.get("nixpkgs"), 80)
    # A commit, or the name of a directory in the store: as short as Git does it
    if re.fullmatch(r"[0-9a-f]{40}|[0-9a-z]{32}-source", revision):
        revision = revision[:7]
    source = revision if "nixpkgs" in revision else f"nixpkgs {revision}".strip()
    return [
        ("Download", download or "Size unknown"),
        ("Space on disk", disk or "Unknown"),
        ("Licence", licence(plan)),
        ("Package", package),
        ("Website", one_line(host(plan.get("homepage")), 80) or "Unknown"),
        ("Source", source),
    ]


def notes(plan):
    """What the user should know before a yes."""
    found = []
    if text := run.sandbox_text(plan):
        found.append(one_line(text))
    if plan.get("will_build"):
        found.append(
            "The files come from the vendor and are prepared on this computer."
        )
    if plan.get("warning"):
        found.append(one_line(plan["warning"]))
    return found


def accept_label(plan, files=()):
    start = "Open" if files else "Start"
    return start if plan.get("download_bytes") == 0 else f"Download and {start}"


def first_step(plan):
    """What happens after the button, until Nix tells more."""
    if accept_label(plan) == "Start":
        return "Starting the app…"
    return "Starting the download…"


def file_kinds(paths):
    """The types of the files, each with the more general types that are in the list.

    They come from the MIME database, which also looks into the file.
    """
    name = Gio.FILE_ATTRIBUTE_STANDARD_CONTENT_TYPE
    try:
        known = search.load_types()
    except (OSError, ValueError):
        known = {}  # The window tells about it
    found, general = {}, {}
    for path in paths:
        try:
            info = Gio.File.new_for_path(path).query_info(
                name, Gio.FileQueryInfoFlags.NONE, None
            )
            kind = info.get_content_type()
        except GLib.Error:
            kind = None
        # This is slow, and many files have the same type
        if kind and kind not in general:
            general[kind] = [
                other
                for other in known
                if other != kind and Gio.content_type_is_a(kind, other)
            ]
        found[path] = [kind, *general[kind]] if kind else []
    return found


def file_title(files):
    """The heading above the apps. The name can be anything."""
    if len(files) > 1:
        return f"Apps That Open These {len(files)} Files"
    return f"Apps That Open “{one_line(os.path.basename(files[0]), 60)}”"


def purpose(app):
    return one_line(app["generic"] or app["description"], 120)


def setting_lines(details):
    """The lines for the configuration, without the text around them."""
    lines = [line for line in details.splitlines() if line.endswith(";")]
    return "\n".join(lines) or details


def many_lines(text):
    """Messages of Nix can contain anything, also commands for the terminal."""
    return run.printable(run.ANSI_RE.sub("", str(text or ""))).strip()


# ----------------------------------------------------------------------------
# Parts of the window
# ----------------------------------------------------------------------------


def animations():
    settings = Gtk.Settings.get_default()
    if settings is None:
        return True
    # Newer versions of GTK have a second setting for this
    reduced = settings.find_property("gtk-interface-reduced-motion") is not None and (
        settings.props.gtk_interface_reduced_motion != Gtk.ReducedMotion.NO_PREFERENCE
    )
    return settings.props.gtk_enable_animations and not reduced


def named(widget, name):
    """The name for screen readers."""
    widget.update_property([Gtk.AccessibleProperty.LABEL], [name])
    return widget


def label(text="", *classes, **properties):
    """A text that wraps, also in the middle of a long word, but without a hyphen."""
    attributes = Pango.AttrList()
    attributes.insert(Pango.attr_insert_hyphens_new(False))
    return Gtk.Label(
        label=text,
        attributes=attributes,
        wrap=True,
        wrap_mode=Pango.WrapMode.WORD_CHAR,
        css_classes=list(classes),
        **properties,
    )


def app_icon(path, pixels):
    image = Gtk.Image(
        pixel_size=pixels, accessible_role=Gtk.AccessibleRole.PRESENTATION
    )
    if path:
        # A file icon is drawn in the size and the scale of the screen
        image.set_from_gicon(Gio.FileIcon.new(Gio.File.new_for_path(path)))
    else:
        image.set_from_icon_name("deferred-apps-package-symbolic")
    return image


def pill(text, action, *classes):
    child = label(text, justify=Gtk.Justification.CENTER)
    button = Gtk.Button(child=child, css_classes=["pill", *classes])
    button.connect("clicked", lambda _: action())
    return button


class Row(Adw.ActionRow):
    """An app in the list."""

    def __init__(self, app, pick):
        super().__init__(
            title=one_line(app["name"], 80),
            use_markup=False,
            title_lines=1,
            subtitle_lines=1,
            activatable=True,
        )
        self.attribute = app["attribute"]
        self.add_prefix(app_icon(app["icon"], ICON_SMALL))
        self.status = Gtk.Label(css_classes=["caption", "numeric"])
        self.add_suffix(self.status)
        self.connect("activated", lambda _: pick(self.attribute))
        # Otherwise screen readers only get the title, and not the name from show()
        self.reset_relation(Gtk.AccessibleRelation.LABELLED_BY)
        self.narrow = None

    def show(self, app, narrow):
        status = run.status_text(app)
        self.status.set_label(status)
        ready = app["state"] == "ready"
        self.status.set_css_classes(
            ["caption", "numeric", "ready" if ready else "dimmed"]
        )
        self.status.set_visible(not narrow)
        self.set_subtitle_lines(2 if narrow else 1)
        kind = purpose(app)
        self.set_subtitle(f"{status} · {kind}" if narrow else kind)
        named(self, f"{self.get_title()}, {kind}, {status}")


class SearchPage(Adw.NavigationPage):
    """The field and the results."""

    def __init__(self, window, words, kinds):
        super().__init__(title=TITLE, tag="search")
        self.window = window
        self.kinds = kinds
        self.rows = {}
        self.shown = []
        self.waiting = []
        self.more = None
        self.narrow = False
        self.ready = set()

        self.entry = Gtk.SearchEntry(
            placeholder_text="Name or purpose, such as “video editor”",
            search_delay=60,
            hexpand=True,
        )
        named(self.entry, "Search for an app")
        self.entry.set_text(one_line(words, search.MAX_QUERY))
        self.entry.set_position(-1)
        self.entry.connect("search-changed", lambda _: self.search())
        self.entry.connect("activate", lambda _: self.pick_first())
        self.entry.connect("stop-search", lambda _: self.escape())
        # Typing goes to the field, also while a result has the focus
        self.entry.set_key_capture_widget(self)
        keys = Gtk.EventControllerKey()
        keys.connect("key-pressed", self.key_in_entry)
        self.entry.add_controller(keys)

        self.banner = Adw.Banner(use_markup=False)
        self.heads = [
            Gtk.Label(
                xalign=0, css_classes=["heading"], ellipsize=Pango.EllipsizeMode.MIDDLE
            )
            for _ in range(2)
        ]
        self.lists = []
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
        for head in self.heads:
            rows = Gtk.ListBox(
                selection_mode=Gtk.SelectionMode.NONE,
                css_classes=["boxed-list"],
                margin_bottom=12,
            )
            rows.connect("keynav-failed", self.leave_list)
            self.lists.append(rows)
            box.append(head)
            box.append(rows)
        self.scroll = Gtk.ScrolledWindow(
            hscrollbar_policy=Gtk.PolicyType.NEVER,
            child=Adw.Clamp(
                child=box,
                maximum_size=620,
                margin_top=6,
                margin_bottom=12,
                margin_start=12,
                margin_end=12,
            ),
        )
        self.status = Adw.StatusPage()
        self.stack = Gtk.Stack(vexpand=True)
        self.stack.add_named(self.scroll, "list")
        self.stack.add_named(self.status, "status")

        view = Adw.ToolbarView(content=self.stack)
        view.add_top_bar(Adw.HeaderBar())
        view.add_top_bar(
            Adw.Clamp(
                child=self.entry,
                maximum_size=620,
                margin_start=12,
                margin_end=12,
                margin_bottom=12,
            )
        )
        view.add_top_bar(self.banner)
        self.set_child(view)

    # What the user does

    def key_in_entry(self, _controller, key, _code, _state):
        if key in (Gdk.KEY_Down, Gdk.KEY_KP_Down):
            return self.scroll.child_focus(Gtk.DirectionType.TAB_FORWARD)
        return False

    def leave_list(self, rows, direction):
        """The arrow keys go from one list to the other, and up to the field."""
        lists = [r for r in self.lists if r.get_visible()]
        place = lists.index(rows)
        if direction == Gtk.DirectionType.UP and place == 0:
            self.entry.grab_focus()
            return True
        if direction == Gtk.DirectionType.UP:
            return lists[place - 1].child_focus(direction)
        if direction == Gtk.DirectionType.DOWN and place + 1 < len(lists):
            return lists[place + 1].child_focus(direction)
        return False

    def pick_first(self):
        # The field reports changes a moment later, and Enter can be faster
        self.search()
        if (self.entry.get_text().strip() or self.window.files) and self.shown:
            self.window.actions.pick(self.shown[0]["attribute"])

    def escape(self):
        if self.entry.get_text():
            self.entry.set_text("")
        else:
            self.window.close()

    # Results

    def search(self, again=False):
        words = one_line(self.entry.get_text(), search.MAX_QUERY)
        if again:
            self.words = None
            self.ready = search.ready_attributes()
        if words == getattr(self, "words", None):
            return
        self.words = words
        try:
            if self.window.files and not words:
                apps = search.for_file(self.kinds, self.ready)
            else:
                limit = PICK_RESULTS if words else len(search.load_index())
                apps = search.search(words, limit, self.ready)
            self.fill(apps, words)
        except Exception as error:  # noqa: BLE001 - a broken list must not end the window
            self.say(
                "deferred-apps-error-symbolic",
                "The List of Apps Could Not Be Read",
                "Install the app search again.",
            )
            with contextlib.suppress(OSError):
                print(f"deferred-apps: {error!r}", file=sys.stderr)

    def fill(self, apps, words):
        if self.more:
            self.more()
            self.more = None
        self.shown = apps
        focus = self.window.get_focus()
        if focus is not None and focus.is_ancestor(self.scroll):
            # Somebody has typed on in the list. No key would work without the row.
            self.entry.get_delegate().grab_focus_without_selecting()
        for rows in self.lists:
            rows.remove_all()
        files = [] if words else self.window.files
        if not apps and files:
            self.say(
                "deferred-apps-search-symbolic",
                "No App Found for This File",
                "Search for one above. It opens the file after the download.",
            )
            self.window.announce("No app found for this file")
            return
        if not apps:
            self.say(
                "deferred-apps-search-symbolic",
                "No App Found",
                "Try another word, or say what the app is for, such as “music player”.",
            )
            self.window.announce("No app found")
            return
        # Without words, the apps that are here come first, under their own heading
        whole = not words and not files
        here = [app for app in apps if whole and app["state"] == "ready"]
        self.heads[0].set_label("On This Computer")
        self.heads[1].set_label(file_title(files) if files else "All Apps")
        self.heads[0].set_visible(bool(here))
        self.lists[0].set_visible(bool(here))
        self.heads[1].set_visible(not words)
        places = [(self.lists[0], app) for app in here]
        places += [(self.lists[1], app) for app in apps if app not in here]
        self.waiting = places
        self.add_rows(FIRST_ROWS)
        self.stack.set_visible_child_name("list")
        self.scroll.get_vadjustment().set_value(0)
        if not whole:
            count = len(apps)
            self.window.announce("1 app found" if count == 1 else f"{count} apps found")

    def add_rows(self, count):
        self.more = None
        now, self.waiting = self.waiting[:count], self.waiting[count:]
        for rows, app in now:
            attribute = app["attribute"]
            if attribute not in self.rows:
                self.rows[attribute] = Row(app, self.window.actions.pick)
            self.rows[attribute].show(app, self.narrow)
            rows.append(self.rows[attribute])
        if self.waiting:
            self.more = after(30, self.add_rows, 10)

    def set_narrow(self, narrow):
        self.narrow = narrow
        shown = {app["attribute"]: app for app in self.shown}
        for attribute, row in self.rows.items():
            if attribute in shown:
                row.show(shown[attribute], narrow)

    def say(self, icon, title, description):
        """A page instead of the list. Only fixed texts, because it knows markup."""
        self.status.set_icon_name(icon)
        self.status.set_title(title)
        self.status.set_description(description)
        self.stack.set_visible_child_name("status")

    def set_offline(self, reason):
        if reason:
            self.banner.set_title(f"{reason} Apps marked “Ready” still start.")
        self.banner.set_revealed(bool(reason))


class Card(Adw.NavigationPage):
    """One app: what it is, and below it the question, the progress or an error."""

    def __init__(self, window, app, direct):
        name = one_line(app["name"], 80)
        super().__init__(title=name)
        self.window = window
        self.attribute = app["attribute"]
        self.name = name
        self.direct = direct  # opened without the list
        self.busy = False
        self.tiny = window.width_class() == TINY
        self.timers = []

        # It has the focus, and not a button: the Enter that picked the app would
        # otherwise press it
        self.content = Gtk.Box(
            orientation=Gtk.Orientation.VERTICAL,
            css_classes=["card-page"],
            focusable=True,
            accessible_role=Gtk.AccessibleRole.GROUP,
        )
        picture = app_icon(app["icon"], ICON_LARGE)
        picture.add_css_class("icon")
        self.content.append(picture)
        centre = {"justify": Gtk.Justification.CENTER}
        title = label(
            name, "title-1", accessible_role=Gtk.AccessibleRole.HEADING, **centre
        )
        self.content.append(title)
        about = one_line(app["description"] or app["generic"])
        self.kind = label(about, "dimmed", "kind", **centre)
        self.content.append(self.kind)
        named(self.content, f"{name}, {about}")
        # Above the facts, so that it is on a small screen before the button works
        self.notes = Gtk.Box(
            orientation=Gtk.Orientation.VERTICAL,
            spacing=6,
            css_classes=["card", "notes"],
            visible=False,
        )
        self.content.append(self.notes)
        self.facts = Gtk.ListBox(
            selection_mode=Gtk.SelectionMode.NONE, css_classes=["boxed-list", "facts"]
        )
        self.content.append(self.facts)
        self.code = label("", "card", "code", "monospace", xalign=0, selectable=True)
        self.code.set_visible(False)
        self.content.append(self.code)

        self.message = label("", **centre)
        self.message_box = Gtk.Box(spacing=8, halign=Gtk.Align.CENTER)
        self.spinner = Adw.Spinner()
        self.warning = Gtk.Image(
            icon_name="deferred-apps-error-symbolic",
            css_classes=["error"],
            accessible_role=Gtk.AccessibleRole.PRESENTATION,
        )
        for part in (self.spinner, self.warning, self.message):
            self.message_box.append(part)
        self.bar = Gtk.ProgressBar()
        named(self.bar, f"Download of {name}")
        self.pulse = None
        self.buttons = Adw.WrapBox(
            child_spacing=12, line_spacing=12, align=0.5, halign=Gtk.Align.CENTER
        )
        actions = Gtk.Box(
            orientation=Gtk.Orientation.VERTICAL, spacing=12, css_classes=["actions"]
        )
        for part in (self.message_box, self.bar, self.buttons):
            actions.append(part)

        view = Adw.ToolbarView(
            content=Gtk.ScrolledWindow(
                hscrollbar_policy=Gtk.PolicyType.NEVER,
                child=Adw.Clamp(child=self.content, maximum_size=460),
            )
        )
        view.add_top_bar(Adw.HeaderBar(show_title=False))
        view.add_bottom_bar(Adw.Clamp(child=actions, maximum_size=460))
        self.set_child(view)
        self.first_facts = first_facts(app)
        self.show_facts(self.first_facts)
        self.connect("showing", lambda _: self.rest_focus())
        self.connect("hidden", lambda _: self.forget_timers())

    # Parts

    def show_facts(self, values):
        self.values = values
        self.facts.remove_all()
        for title, value in values:
            box = Gtk.Box(spacing=18)
            name = Gtk.Label(label=title, css_classes=["dimmed"], xalign=0, yalign=0)
            fact = label(value, "numeric", hexpand=True, xalign=1)
            fact.set_justify(Gtk.Justification.RIGHT)
            if self.tiny:
                box.set_orientation(Gtk.Orientation.VERTICAL)
                box.set_spacing(3)
                fact.set_xalign(0)
                fact.set_justify(Gtk.Justification.LEFT)
            box.append(name)
            box.append(fact)
            row = Gtk.ListBoxRow(child=box, activatable=False, focusable=False)
            self.facts.append(named(row, f"{title}: {value}"))

    def set_tiny(self, tiny):
        if tiny != self.tiny:
            self.tiny = tiny
            self.show_facts(self.values)

    def rest_focus(self):
        """Take the focus from all buttons. Tab leads to them."""
        self.content.grab_focus()

    def arm(self, button):
        """A second click or key for what was here before must not press this one."""
        button.set_sensitive(False)
        self.timers.append(after(ARM_AFTER, button.set_sensitive, True))

    def forget_timers(self):
        for cancel in self.timers:
            cancel()
        self.timers = []
        if self.pulse:
            GLib.source_remove(self.pulse)
            self.pulse = None

    def say(self, message="", spinner=False, error=False):
        self.message.set_label(message)
        self.message.set_css_classes(["error"] if error else ["dimmed"])
        self.spinner.set_visible(spinner and animations())
        self.warning.set_visible(error)
        self.message_box.set_visible(bool(message))

    def change(self, *buttons, busy=False):
        """Put these buttons where the last ones were."""
        self.forget_timers()
        self.rest_focus()
        self.buttons.remove_all()
        for button in buttons:
            self.buttons.append(button)
            self.arm(button)
        self.bar.set_visible(False)
        self.code.set_visible(False)
        self.facts.set_visible(True)
        self.busy = busy
        # Only Cancel ends a download, not a gesture or the Escape key
        self.set_can_pop(not busy)

    # States

    def looking_up(self, text="Looking the app up…"):
        text_later = accept_label({}, self.window.files)
        button = pill(text_later, self.window.actions.accept)
        self.change(button)
        self.forget_timers()  # it stays off
        self.show_facts(self.first_facts)
        self.say(text, spinner=True)

    def ask(self, plan, changed=False):
        if plan.get("description"):
            self.kind.set_label(one_line(plan["description"]))
        self.show_facts(facts(self.attribute, plan))
        while old := self.notes.get_first_child():
            self.notes.remove(old)
        for text in notes(plan):
            self.notes.append(label(text, xalign=0))
        self.notes.set_visible(bool(notes(plan)))
        text = accept_label(plan, self.window.files)
        self.change(pill(text, self.window.actions.accept, "suggested-action"))
        self.say("The package has changed. Please check it again." if changed else "")
        amount = size(plan.get("download_bytes")) or "size unknown"
        here = plan.get("download_bytes") == 0
        parts = [text if here else f"{text}, {amount}", *notes(plan)]
        self.window.announce(". ".join(part.rstrip(".") for part in parts))

    def progress(self, percent, text):
        if not self.busy:
            self.change(pill("Cancel", self.window.actions.cancel), busy=True)
            self.window.announce(text)
        self.bar.set_visible(True)
        if percent is None:
            self.say(text)
            if animations():
                if not self.pulse:
                    self.pulse = GLib.timeout_add(80, self.move_bar)
            else:
                self.bar.set_visible(False)
            return
        if self.pulse:
            GLib.source_remove(self.pulse)
            self.pulse = None
        percent = max(0, min(100, percent))
        self.bar.set_fraction(percent / 100)
        self.say(f"{text} · {percent}%")
        self.message.add_css_class("numeric")

    def move_bar(self):
        self.bar.pulse()
        return GLib.SOURCE_CONTINUE

    def cancelling(self):
        self.change(busy=True)
        self.say("Cancelling…", spinner=True)

    def error(self, message, details="", again=True, setting=False):
        """`setting`: the details are what the user has to do, so show them at once."""
        if self.values is self.first_facts:
            self.show_facts([fact for fact in self.values if fact[1] != UNKNOWN])
        details = many_lines(details)
        buttons = []
        if again:
            buttons.append(
                pill("Try Again", self.window.actions.retry, "suggested-action")
            )
        if details and setting:
            buttons.append(
                pill("Copy", lambda: self.window.copy(setting_lines(details)))
            )
        elif details:
            buttons.append(pill("Details", lambda: self.window.show_details(details)))
        self.change(*buttons)
        if details and setting:
            self.code.set_label(details)
            self.code.set_visible(True)
            self.facts.set_visible(False)
        self.say(message, error=not setting)
        self.window.announce(message, urgent=True)


class Window(Adw.Window):
    def __init__(self, actions, words="", files=(), kinds=()):
        load_style()
        super().__init__(
            title=TITLE,
            default_width=560,
            default_height=720,
            width_request=360,
            height_request=360,
        )
        self.actions = actions
        self.card = None
        self.direct = False
        self.words = words
        self.files = files
        self.network = None
        self.page = SearchPage(self, words, kinds)
        self.pages = Adw.NavigationView(pop_on_escape=False)
        self.pages.connect("popped", self.left_card)
        self.toasts = Adw.ToastOverlay(child=self.pages)
        self.set_content(self.toasts)
        self.connect("close-request", self.closing)

        # GTK uses the last one that fits. "sp" grows with the size of the text.
        self.points = {}
        for width in (NARROW, TINY):
            condition = Adw.BreakpointCondition.parse(f"max-width: {width}sp")
            point = Adw.Breakpoint.new(condition)
            self.points[point] = width
            self.add_breakpoint(point)
        self.connect("notify::current-breakpoint", lambda *_: self.fit())

        for scope, keys, action in (
            (Gtk.ShortcutScope.LOCAL, "Escape", self.escape),
            (Gtk.ShortcutScope.MANAGED, "<Control>w|<Control>q", self.close),
            (Gtk.ShortcutScope.MANAGED, "<Control>f", self.find),
        ):
            controller = Gtk.ShortcutController(scope=scope)
            controller.add_shortcut(
                Gtk.Shortcut(
                    trigger=Gtk.ShortcutTrigger.parse_string(keys),
                    action=Gtk.CallbackAction.new(self.shortcut, action),
                )
            )
            self.add_controller(controller)

    @staticmethod
    def shortcut(_widget, _arguments, action):
        action()
        return True

    def width_class(self):
        """NARROW, TINY or None for a window with enough space."""
        return self.points.get(self.get_current_breakpoint())

    def fit(self):
        self.page.set_narrow(self.width_class() is not None)
        if self.card is not None:
            self.card.set_tiny(self.width_class() == TINY)

    # Pages

    def show_search(self):
        """The list as the only page."""
        self.pages.replace([self.page])
        self.page.search(again=True)
        self.page.entry.grab_focus()

    def open_card(self, app):
        """The page of an app, above the list if that is there."""
        self.direct = self.pages.get_visible_page() is None
        self.card = Card(self, app, self.direct)
        if self.direct:
            self.pages.replace([self.page, self.card])
        else:
            self.pages.push(self.card)
        return self.card

    def left_card(self, _view, page):
        if page is self.card:
            self.card = None
            self.actions.leave()
            self.page.search(again=True)
            self.page.entry.grab_focus()

    def appear(self):
        """Show the window. The rest can wait until it is on the screen."""
        first = not self.get_mapped()
        self.present()
        if first and self.network is None:
            after(50, self.watch_network)

    def disappear(self):
        self.set_visible(False)

    # Keys and closing

    def escape(self):
        if self.card is None:
            self.page.escape()
        elif self.card.busy:
            return
        elif self.direct:
            self.close()  # back to where the user came from
        else:
            self.pages.pop()

    def find(self):
        if self.card is None:
            self.page.entry.grab_focus()

    def closing(self, _window):
        self.disappear()
        self.actions.close()
        return True

    # Messages

    def announce(self, text, urgent=False):
        """For screen readers."""
        # Without a bus for them GTK uses a stand-in, and that crashes here (GTK 4.24)
        context = self.get_at_context()
        if context is None or context.__gtype__.name != "GtkAtSpiContext":
            return
        level = Gtk.AccessibleAnnouncementPriority
        Gtk.Accessible.announce(self, text, level.HIGH if urgent else level.MEDIUM)

    def tell(self, text):
        self.toasts.add_toast(Adw.Toast(title=text, use_markup=False))

    def copy(self, text):
        self.get_clipboard().set(text)
        self.tell("Copied")

    def show_details(self, details):
        text = Gtk.TextView(
            editable=False,
            cursor_visible=False,
            monospace=True,
            wrap_mode=Gtk.WrapMode.WORD_CHAR,
            top_margin=12,
            bottom_margin=12,
            left_margin=12,
            right_margin=12,
        )
        text.get_buffer().set_text(details)
        named(text, "Details")
        copy = Gtk.Button(label="Copy")
        copy.connect("clicked", lambda _: self.copy(details))
        header = Adw.HeaderBar()
        header.pack_start(copy)
        view = Adw.ToolbarView(
            content=Gtk.ScrolledWindow(child=text),
            top_bar_style=Adw.ToolbarStyle.RAISED,
        )
        view.add_top_bar(header)
        dialog = Adw.Dialog(
            title="Details", child=view, content_width=640, content_height=440
        )
        dialog.set_focus(text)
        dialog.present(self)

    # Network

    def watch_network(self):
        """Only reads what the system knows, and sends nothing."""
        self.network = Gio.NetworkMonitor.get_default()
        self.network.connect("network-changed", lambda *_: self.show_network())
        self.show_network()

    def show_network(self):
        if os.environ.get("DEFERRED_APPS_OFFLINE") == "1":
            self.page.set_offline("Downloads are turned off.")
        elif not self.network.get_network_available():
            self.page.set_offline("You are offline.")
        else:
            self.page.set_offline(None)


def check_display():
    """Raises a WindowError if GTK cannot show anything."""
    if not Gtk.init_check() or Gdk.Display.get_default() is None:
        raise WindowError("Failed to open display")
    Adw.init()
