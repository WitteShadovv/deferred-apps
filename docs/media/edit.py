"""Make the video from a recording, as storyboard.toml says. Started by record.sh.

Every shot shows recorded frames at the time at which they were on the screen.
Only the camera, the captions, the clock and the card at the end are added here.
"""

import bisect
import io
import json
import pathlib
import re
import subprocess
import sys
import tomllib

from PIL import Image, ImageDraw, ImageFont

HERE = pathlib.Path(__file__).parent
WIDTH, HEIGHT = 1280, 720
PICTURE = 608  # the rest, below the picture, is for the captions
FPS = 30

# The colours of the icon, and a dark and a light one that go with them.
TEAL = "#23897f"
YELLOW = "#f4b62c"
DARK = "#0d2b28"
LIGHT = "#f3f7f5"
QUIET = "#9cc4be"


def ease(part):
    part = min(1, max(0, part))
    return part**3 * (10 - 15 * part + 6 * part**2)


def mix(a, b, part):
    return tuple(x + (y - x) * part for x, y in zip(a, b))


class Recording:
    """The frames of a recording. They can only be asked for in order."""

    def __init__(self, directory):
        take = json.loads((directory / "take.json").read_text())
        self.times, self.marks = take["frames"], take["marks"]
        self.launchers = f"{take['launchers'] / 1e6:.1f} MB"
        self.size = tuple(take["size"])
        self.file = directory / "raw.mkv"
        self.decoder = None
        self.open()

    def close(self):
        if self.decoder:
            self.decoder.kill()
            self.decoder.wait()

    def open(self):
        self.close()
        self.decoder = subprocess.Popen(
            ["ffmpeg", "-v", "error", "-i", str(self.file), "-fps_mode", "passthrough"]
            + ["-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
            stdout=subprocess.PIPE,
            bufsize=1 << 24,
        )
        self.index, self.pixels = -1, b""

    def time(self, text):
        """The second that "mark", "mark+1.5" or "mark-0.2" stands for."""
        mark, offset = re.fullmatch(r"([a-z-]*[a-z])([+-][\d.]+)?", text).groups()
        return self.marks[mark] + float(offset or 0)

    def frame(self, moment):
        wanted = max(0, bisect.bisect_right(self.times, moment + 1e-6) - 1)
        if wanted < self.index:
            self.open()
        if wanted > self.index:
            while self.index < wanted:
                self.pixels = self.decoder.stdout.read(self.size[0] * self.size[1] * 3)
                self.index += 1
            self.image = Image.frombuffer("RGB", self.size, self.pixels)
        return self.image


class Editor:
    def __init__(self, recording, font, storyboard):
        self.recording, self.storyboard = recording, storyboard
        self.font_files = font / "share/fonts/opentype"
        self.fonts = {}
        # The texts below the picture, those before them, and the seconds since.
        self.texts, self.texts_before, self.texts_age = None, None, 0

    def font(self, size, weight="SemiBold"):
        if (size, weight) not in self.fonts:
            path = self.font_files / f"AtkinsonHyperlegibleNext-{weight}.otf"
            self.fonts[size, weight] = ImageFont.truetype(str(path), size)
        return self.fonts[size, weight]

    def view(self, shot, seconds):
        """Where the camera is: left, top and width, in pixels of the recording."""
        views = self.storyboard["views"]
        place = views[shot["view"]]
        for move in shot.get("move", []):
            start = self.recording.time(move["at"]) - self.recording.time(shot["from"])
            start /= shot.get("speed", 1)
            part = ease((seconds - start) / move.get("take", 0.9))
            place = mix(place, views[move["to"]], part)
        return place

    def picture(self, shot, seconds):
        begin = self.recording.time(shot["from"])
        moment = begin + seconds * shot.get("speed", 1)
        x, y, width = self.view(shot, seconds)
        height = width * PICTURE / WIDTH
        image = self.recording.frame(moment).resize(
            (WIDTH, PICTURE), Image.Resampling.LANCZOS, (x, y, x + width, y + height)
        )
        return image, moment

    def band(self, frame, shot, moment):
        """The strip below the picture, with the caption, a remark and the clock."""
        passed = -1
        note = shot.get("note", "")
        if "clock" in shot:
            note = note or "real time"
            start = self.recording.time(shot["clock"])
            passed = moment - start
            if "clock-stop" in shot:
                whole = self.recording.time(shot["clock-stop"]) - start
                if passed >= whole:
                    passed, note = whole, shot["stopped"]
        warn = "speed" in shot or "cut" in note
        texts = (self.caption, note, warn, passed >= 0)
        if texts != self.texts:
            # The first ones are there at once: they are on the still picture that
            # a page shows before the video plays.
            self.texts_before, self.texts_age = self.texts or texts, 0
            self.texts = texts
        part = ease(self.texts_age / 0.2)
        self.texts_age += 1 / FPS
        band = self.strip(*texts)
        if part < 1:
            band = Image.blend(self.strip(*self.texts_before), band, part)
        frame.paste(band, (0, PICTURE))
        if passed >= 0:
            middle = PICTURE + 34
            self.clock(ImageDraw.Draw(frame), WIDTH - 44, middle, f"{passed:.1f} s")

    def strip(self, caption, note, warn, below_clock):
        """Write the caption, and a remark on the right.

        It is on yellow if the time in the picture is not the real one.
        """
        band = Image.new("RGB", (WIDTH, HEIGHT - PICTURE), DARK)
        draw = ImageDraw.Draw(band)
        draw.rectangle((0, 0, WIDTH, 3), TEAL)
        middle, right = band.height // 2 + 2, WIDTH - 44
        draw.text((44, middle), caption, LIGHT, self.font(42), "lm")
        if not note:
            return band
        font = self.font(26 if below_clock else 30)
        half = 17 if below_clock else 20
        if below_clock:
            middle = 80
        if warn:
            left = right - 28 - font.getlength(note)
            box = (left, middle - half, right, middle + half)
            draw.rounded_rectangle(box, 10, YELLOW)
            draw.text((right - 14, middle), note, DARK, font, "rm")
        else:
            draw.text((right, middle), note, QUIET, font, "rm")
        return band

    def clock(self, draw, right, middle, text):
        """Write the time so that the digits stay in their place."""
        font = self.font(50, "Bold")
        digit = max(font.getlength(char) for char in "0123456789")
        for char in reversed(text):
            width = digit if char.isdigit() else font.getlength(char)
            draw.text((right - width / 2, middle), char, YELLOW, font, "mm")
            right -= width

    def card(self):
        text = self.storyboard["card"]
        card = Image.new("RGB", (WIDTH, HEIGHT), DARK)
        icon = subprocess.run(
            ["resvg", "--width", "190", str(HERE / "../images/icon.svg"), "-c"],
            check=True,
            stdout=subprocess.PIPE,
        ).stdout
        icon = Image.open(io.BytesIO(icon)).convert("RGBA")
        card.paste(icon, ((WIDTH - icon.width) // 2, 60), icon)
        draw = ImageDraw.Draw(card)
        middle = WIDTH // 2
        draw.text((middle, 318), text["name"], LIGHT, self.font(80, "Bold"), "mm")
        draw.text((middle, 402), text["line"], LIGHT, self.font(42, "Medium"), "mm")
        for number, line in enumerate(text["limits"]):
            place = (middle, 474 + 44 * number)
            draw.text(place, line, LIGHT, self.font(34, "Medium"), "mm")
        draw.text((middle, 604), text["address"], YELLOW, self.font(38), "mm")
        draw.text((middle, 656), text["version"], QUIET, self.font(28), "mm")
        return card

    def frames(self):
        """Yield every frame of the video, and the name of its shot."""
        for shot in self.storyboard["shot"]:
            begin = self.recording.time(shot["from"])
            length = (self.recording.time(shot["to"]) - begin) / shot.get("speed", 1)
            self.caption = shot["caption"].format(
                launchers=self.recording.launchers, **self.storyboard["facts"]
            )
            for number in range(round(length * FPS)):
                image, moment = self.picture(shot, number / FPS)
                frame = Image.new("RGB", (WIDTH, HEIGHT))
                frame.paste(image, (0, 0))
                self.band(frame, shot, moment)
                yield shot["name"], frame
        card, dark = self.card(), Image.new("RGB", (WIDTH, HEIGHT), DARK)
        for number in range(round(self.storyboard["card"]["seconds"] * FPS)):
            seconds = number / FPS
            if seconds < 0.25:
                yield "card", Image.blend(frame, dark, ease(seconds / 0.25))
            else:
                yield "card", Image.blend(dark, card, ease((seconds - 0.25) / 0.35))


def ffmpeg(*arguments, **options):
    command = ["ffmpeg", "-v", "error", "-y", *map(str, arguments)]
    return subprocess.Popen(command, **options)


def still(recording, storyboard, name, file):
    """Save a part of one recorded frame, without any addition."""
    place = storyboard["still"][name]
    x, y, width, height = place["area"]
    image = recording.frame(recording.time(place["at"]))
    image = image.crop((x, y, x + width, y + height))
    image.quantize(256, dither=Image.Dither.NONE).save(file, optimize=True)


def first_launch(take):
    return json.loads((take / "take.json").read_text())["seconds"]["first"]


def main():
    out, *takes = map(pathlib.Path, sys.argv[1:])
    storyboard = tomllib.loads((HERE / "storyboard.toml").read_text())
    # Of several takes, the one whose first launch took the middle time.
    takes.sort(key=first_launch)
    source = takes[(len(takes) - 1) // 2]
    print(f"using {source}, first launch {first_launch(source)} s")
    editor = Editor(Recording(source), out / "font", storyboard)

    master = out / "master.mkv"
    encoder = ffmpeg(
        *("-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{WIDTH}x{HEIGHT}"),
        *("-r", FPS, "-i", "-", "-c:v", "libx264rgb", "-preset", "veryfast"),
        *("-crf", "0", master),
        stdin=subprocess.PIPE,
    )
    shots, count = [], 0
    for count, (name, frame) in enumerate(editor.frames()):
        if not shots or shots[-1]["name"] != name:
            shots.append({"name": name, "start": round(count / FPS, 2)})
        encoder.stdin.write(frame.tobytes())
    encoder.stdin.close()
    encoder.wait()
    (out / "cut.json").write_text(
        json.dumps({"seconds": round((count + 1) / FPS, 2), "shots": shots}, indent=2)
        + "\n"
    )

    clean = ("-map_metadata", "-1", "-fflags", "+bitexact")
    webp = storyboard["webp"]
    jobs = [
        ffmpeg(
            *("-i", master, *clean, "-c:v", "libx264", "-preset", "slow", "-crf", 19),
            "-vf",
            "scale=out_color_matrix=bt709:out_range=tv,"
            "setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709",
            *("-pix_fmt", "yuv420p", "-movflags", "+faststart", out / "demo.mp4"),
        ),
        ffmpeg(
            *("-i", master, *clean, "-vf"),
            f"fps={webp['fps']},scale={webp['width']}:-2:flags=lanczos",
            *("-c:v", "libwebp_anim", "-quality", webp["quality"]),
            *("-compression_level", 6, "-loop", 1, out / "demo.webp"),
        ),
    ]
    codes = [job.wait() for job in jobs]
    if any(codes):
        raise SystemExit("ffmpeg failed")
    master.unlink()
    for name in storyboard["still"]:
        still(editor.recording, storyboard, name, out / f"{name}.png")
    editor.recording.close()
    for file in sorted(out.glob("*.[mwp][pen][4bg]*")):
        print(f"{file.stat().st_size:9} bytes  {file}")


main()
