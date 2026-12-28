# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The small drawings at the head of the website's pages, made like things on the Voice Canvas.

Each one is 448 by 256, which is seven by four cells of the board behind it.
Pen strokes wobble a little, always the same way, and their colours are the pens in `app_fixed_colors.dart`.
"""
import html
import math
import random

WIDTH, HEIGHT = 448, 256


class Pen:
    """Strokes by one hand: the same drawing comes out every time."""

    def __init__(self, seed: int) -> None:
        self.hand = random.Random(seed)

    def _near(self, x: float, y: float, slip: float) -> tuple[int, int]:
        return round(x + self.hand.uniform(-slip, slip)), round(y + self.hand.uniform(-slip, slip))

    def _smooth(self, points: list[tuple[float, float]], closed: bool = False) -> str:
        spots = [self._near(x, y, 0.8) for x, y in points]
        if closed:
            spots.append(spots[0])
        path = f"M{spots[0][0]} {spots[0][1]}"
        for (ax, ay), (bx, by) in zip(spots[1:-1], spots[2:]):
            end = (bx, by) if (bx, by) == spots[-1] else (round((ax + bx) / 2), round((ay + by) / 2))
            path += f"Q{ax} {ay} {end[0]} {end[1]}"
        return path

    def line(self, *points: tuple[float, float]) -> str:
        """A line through the points, drawn by hand rather than with a ruler."""
        path = ""
        for (ax, ay), (bx, by) in zip(points, points[1:]):
            parts = max(1, round(math.dist((ax, ay), (bx, by)) / 44))
            start = self._near(ax, ay, 0.6)
            path += f"M{start[0]} {start[1]}" if not path else ""
            for n in range(1, parts + 1):
                mid = self._near(ax + (bx - ax) * (n - 0.5) / parts, ay + (by - ay) * (n - 0.5) / parts, 1.6)
                end = self._near(ax + (bx - ax) * n / parts, ay + (by - ay) * n / parts, 0.6)
                path += f"Q{mid[0]} {mid[1]} {end[0]} {end[1]}"
        return path

    def curve(self, *points: tuple[float, float]) -> str:
        return self._smooth(list(points))

    def oval(self, x: float, y: float, rx: float, ry: float) -> str:
        turns = [math.tau * n / 10 - 1.4 for n in range(11)]
        return self._smooth([(x + rx * math.cos(t), y + ry * math.sin(t)) for t in turns])

    def box(self, x: float, y: float, w: float, h: float) -> str:
        return self.line((x, y), (x + w, y), (x + w, y + h), (x, y + h), (x, y - 1))


def ink(colour: str, *paths: str, dashed: bool = False) -> str:
    dash = ' stroke-dasharray="9 8"' if dashed else ""
    return f'<path class="{colour}"{dash} d="{"".join(paths)}"/>'


def tip(x: float, y: float, angle: float, size: float = 9) -> str:
    """The head of an arrow that ends at the point, flying at the angle in degrees."""
    ends = [(x - size * math.cos(math.radians(angle + turn)), y - size * math.sin(math.radians(angle + turn))) for turn in (-32, 32)]
    return f"M{ends[0][0]:.0f} {ends[0][1]:.0f}L{x:.0f} {y:.0f}L{ends[1][0]:.0f} {ends[1][1]:.0f}"


def note(colour: str, x: int, y: int, width: int, *lines: str) -> str:
    words = "".join(f'<text x="{x + 10}" y="{y + 22 + 19 * n}">{html.escape(line, quote=False)}</text>' for n, line in enumerate(lines))
    return f'<rect class="{colour} on" x="{x}" y="{y}" width="{width}" height="{14 + 19 * len(lines)}" rx="6"/>{words}'


def frame(colour: str, x: int, y: int, width: int, height: int, title: str) -> str:
    return (f'<rect class="{colour} on" x="{x}" y="{y}" width="{width}" height="{height}" rx="3"/>'
            f'<path class="{colour} bar" d="M{x} {y}h{width}v20h-{width}z"/><text class="name" x="{x + 7}" y="{y + 14}">{title}</text>')


def cursor(colour: str, x: int, y: int, name: str) -> str:
    wide = 14 + round(6.7 * len(name))
    return (f'<path class="{colour} hand" d="M{x} {y}l4 17 4-6 8-2z"/><rect class="{colour} hand" x="{x + 13}" y="{y + 14}" width="{wide}" height="18" rx="6"/>'
            f'<text class="who" x="{x + 20}" y="{y + 27}">{name}</text>')


def teapot(pen: Pen, x: float, y: float, size: float = 1) -> str:
    """Stands with its feet at the point."""
    def at(dx: float, dy: float) -> tuple[float, float]:
        return x + dx * size, y + dy * size

    return ink(
        "red", pen.oval(*at(0, -26), 25 * size, 19 * size), pen.curve(at(-13, -43), at(-7, -51), at(7, -51), at(13, -43)),
        pen.oval(*at(0, -55), 4 * size, 4 * size), pen.curve(at(-24, -34), at(-41, -39), at(-40, -14), at(-21, -17)),
        pen.curve(at(23, -20), at(33, -21), at(35, -42), at(44, -43), at(37, -35), at(31, -12), at(20, -13)),
        pen.line(at(-8, -7), at(-9, 0), at(-14, 0)), pen.line(at(8, -7), at(9, 0), at(14, 0)),
        f"M{at(-6, -32)[0]:.0f} {at(-6, -32)[1]:.0f}v{5 * size:.0f}M{at(7, -32)[0]:.0f} {at(7, -32)[1]:.0f}v{5 * size:.0f}",
        pen.curve(at(-6, -21), at(0, -16), at(7, -21)))


def door(pen: Pen, x: float, y: float) -> str:
    """Stands on the point, 34 wide and 52 high."""
    return ink("green", pen.line((x - 17, y), (x - 17, y - 32)), pen.curve((x - 17, y - 32), (x - 15, y - 51), (x + 15, y - 51), (x + 17, y - 32)),
               pen.line((x + 17, y - 32), (x + 17, y), (x - 17, y)), pen.oval(x + 9, y - 21, 2, 2))


def ground(pen: Pen, x1: float, x2: float, y: float) -> str:
    ticks = "".join(f"M{x + 6} {y + 6}l-5 9" for x in range(round(x1) + 6, round(x2) - 8, 22))
    return ink("red", pen.line((x1, y), (x2, y)), ticks)


def cube(pen: Pen, x: float, y: float, size: float = 34) -> str:
    lift = size * 0.32
    return ink("yellow", pen.box(x, y, size, size), pen.line((x, y), (x + lift, y - lift), (x + size + lift, y - lift), (x + size + lift, y + size - lift), (x + size, y + size)),
               pen.line((x + size, y), (x + size + lift, y - lift)))


def server(pen: Pen, x: float, y: float) -> str:
    """Two drawers, 78 by 60."""
    return ink("blue", pen.box(x, y, 78, 28), pen.box(x, y + 32, 78, 28), pen.line((x + 40, y + 14), (x + 66, y + 14)),
               pen.line((x + 40, y + 46), (x + 66, y + 46)), pen.oval(x + 13, y + 14, 3, 3), pen.oval(x + 13, y + 46, 3, 3))


def picture(*things: str) -> str:
    return f'<svg class="art" viewBox="0 0 {WIDTH} {HEIGHT}" aria-hidden="true">{"".join(things)}</svg>'


def start() -> str:
    pen = Pen(3)
    return picture(
        ground(pen, 20, 150, 208), teapot(pen, 80, 206, 1.15),
        ink("blue", pen.curve((140, 150), (180, 118), (222, 92), (278, 88)), tip(278, 88, -4), dashed=False),
        ink("blue", pen.curve((146, 176), (190, 172), (236, 176), (280, 184)), tip(280, 184, 9)),
        ink("red", pen.line((296, 114), (400, 114))), door(pen, 346, 113),
        ink("yellow", pen.box(300, 152, 92, 66)), ink("yellow", pen.line((346, 172), (346, 198)), pen.line((333, 185), (359, 185))),
        cursor("pink", 396, 184, "You"))


def join() -> str:
    pen = Pen(8)
    return picture(
        note("pink", 40, 40, 126, "You're invited"), ink("pink", pen.curve((172, 62), (214, 64), (256, 84), (276, 112)), tip(276, 112, 55)),
        ground(pen, 40, 412, 208), teapot(pen, 118, 206, 1.1), door(pen, 316, 206), ink("pink", pen.oval(316, 178, 36, 46)),
        ink("blue", pen.curve((176, 176), (204, 160), (236, 160), (262, 178)), dashed=True), cursor("purple", 366, 96, "Rosa"))


def own() -> str:
    pen = Pen(12)
    return picture(
        frame("green", 212, 40, 196, 172, "Our Space"), cube(pen, 236, 158), cube(pen, 282, 158), cube(pen, 258, 112),
        teapot(pen, 366, 194, 0.8), cube(pen, 60, 146), ink("blue", pen.curve((112, 138), (140, 108), (176, 100), (206, 116)), tip(206, 116, 38)),
        cursor("orange", 92, 176, "Tomas"))


def places() -> str:
    pen = Pen(5)
    return picture(
        ink("purple", pen.curve((40, 92), (16, 88), (24, 58), (48, 62), (56, 34), (96, 36), (102, 60), (128, 60), (126, 92), (104, 92)), pen.line((40, 92), (106, 92))),
        ink("green", pen.line((178, 120), (228, 76), (280, 120)), pen.line((190, 112), (190, 170), (268, 170), (268, 112)), pen.box(218, 136, 22, 34)),
        ink("yellow", pen.box(338, 58, 76, 48), pen.line((326, 118), (426, 118))),
        server(pen, 188, 186), ink("blue", pen.curve((82, 100), (88, 170), (128, 212), (180, 214)), dashed=True),
        ink("blue", pen.curve((376, 126), (370, 178), (330, 212), (274, 214)), dashed=True))


def app() -> str:
    pen = Pen(21)
    return picture(
        ink("blue", pen.box(78, 48, 196, 126), pen.line((78, 174), (56, 198), (296, 198), (274, 174)), pen.line((158, 186), (194, 186))),
        ground(pen, 96, 256, 146), teapot(pen, 146, 145, 0.95), door(pen, 224, 145),
        ink("purple", pen.box(330, 78, 72, 122), pen.line((356, 90), (376, 90))), teapot(pen, 364, 172, 0.62),
        cursor("orange", 192, 60, "Maya"))


def move() -> str:
    pen = Pen(9)
    left = "".join(note("blue", 28, 62 + 44 * n, 98, name) for n, name in enumerate(("# general", "# clips", "# music")))
    right = "".join(note("green", 322, 62 + 44 * n, 98, name) for n, name in enumerate(("# general", "# clips", "# music")))
    return picture(
        frame("blue", 16, 32, 122, 170, "Before"), left, frame("green", 310, 32, 122, 170, "After"), right,
        ink("yellow", pen.curve((148, 92), (186, 58), (254, 58), (298, 86)), tip(298, 86, 38), dashed=False),
        teapot(pen, 224, 176, 1), ink("red", pen.line((180, 178), (272, 178))), cursor("pink", 262, 196, "Priya"))


def host() -> str:
    pen = Pen(14)
    return picture(
        ink("green", pen.line((112, 118), (222, 36), (334, 118)), pen.line((134, 104), (134, 208), (312, 208), (312, 104)),
            pen.line((278, 74), (278, 44), (296, 44), (296, 88))),
        server(pen, 158, 124), teapot(pen, 276, 206, 0.7),
        ink("blue", pen.curve((336, 150), (356, 140), (374, 132), (392, 118)), tip(392, 118, -38)), note("yellow", 344, 72, 92, "Friends"),
        cursor("purple", 60, 150, "Ines"))


def care() -> str:
    pen = Pen(17)
    return picture(
        server(pen, 56, 104), server(pen, 312, 104), ink("yellow", pen.curve((144, 114), (182, 84), (252, 84), (300, 110)), tip(300, 110, 36)),
        ink("yellow", pen.curve((302, 160), (262, 190), (192, 190), (148, 164)), tip(148, 164, 212)), teapot(pen, 222, 160, 0.85),
        note("purple", 180, 32, 88, "Backups"), ink("green", pen.line((332, 196), (344, 210), (372, 178))))


def support() -> str:
    pen = Pen(26)
    return picture(
        ground(pen, 40, 200, 208), door(pen, 88, 207), ink("pink", pen.oval(88, 178, 38, 46)),
        ink("pink", pen.curve((206, 78), (170, 82), (140, 100), (124, 126)), tip(124, 126, 125)), note("pink", 212, 48, 176, "This door opens twice"),
        note("green", 252, 128, 118, "I'll take a look"), cursor("blue", 356, 168, "Maya"))


def privacy() -> str:
    pen = Pen(31)
    return picture(
        ink("yellow", pen.box(178, 112, 92, 78), pen.curve((194, 112), (190, 56), (258, 56), (254, 112)), pen.oval(224, 144, 8, 8), pen.line((224, 152), (224, 170))),
        ink("blue", pen.oval(330, 150, 17, 17), pen.line((348, 150), (408, 150), (408, 164)), pen.line((392, 150), (392, 161))),
        ground(pen, 40, 292, 208), teapot(pen, 104, 206, 1))


def terms() -> str:
    pen = Pen(33)
    return picture(
        frame("blue", 236, 40, 156, 168, "The test"), note("green", 252, 74, 108, "Invited"), note("yellow", 252, 118, 108, "Free"),
        note("pink", 252, 162, 108, "Small"), ground(pen, 40, 200, 208), teapot(pen, 112, 206, 1.1), cursor("purple", 168, 100, "Noor"))


def slack() -> str:
    pen = Pen(37)
    return picture(
        ink("blue", pen.line((52, 60), (110, 60), (136, 86), (136, 178), (52, 178), (52, 60)), pen.line((110, 60), (110, 86), (136, 86)),
            pen.line((70, 110), (118, 110)), pen.line((70, 130), (118, 130)), pen.line((70, 150), (102, 150))),
        ink("yellow", pen.curve((150, 112), (190, 84), (240, 86), (278, 108)), tip(278, 108, 32)), frame("green", 290, 40, 136, 164, "After"),
        note("green", 304, 74, 108, "# general"), note("green", 304, 118, 108, "# projects"), teapot(pen, 212, 192, 0.9), cursor("pink", 372, 170, "Priya"))


def plan() -> str:
    pen = Pen(41)
    crowd = [("pink", 60), ("purple", 128), ("green", 196), ("orange", 264), ("blue", 332)]
    return picture(ground(pen, 24, 424, 184), *(
        ink(colour, pen.oval(x + 30, 116, 13, 13), pen.curve((x + 8, 182), (x + 10, 140), (x + 50, 140), (x + 52, 182))) for colour, x in crowd))
