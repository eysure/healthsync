#!/usr/bin/env python3
"""Draws the HealthSync app icon variants (default, dark, tinted) at 1024px."""
import math
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

SIZE = 1024
SCALE = 4
S = SIZE * SCALE


def heart_points(cx, cy, r, steps=720):
    pts = []
    for i in range(steps):
        t = 2 * math.pi * i / steps
        x = 16 * math.sin(t) ** 3
        y = 13 * math.cos(t) - 5 * math.cos(2 * t) - 2 * math.cos(3 * t) - math.cos(4 * t)
        pts.append((cx + x * r / 17, cy - y * r / 17))
    return pts


def gradient(top, bottom):
    img = Image.new("RGB", (S, S))
    px = img.load()
    for y in range(S):
        f = y / (S - 1)
        c = tuple(round(top[i] + (bottom[i] - top[i]) * f) for i in range(3))
        for x in range(S):
            px[x, y] = c
    return img


def vertical_gradient(top, bottom):
    col = Image.new("RGB", (1, S))
    for y in range(S):
        f = y / (S - 1)
        col.putpixel((0, y), tuple(round(top[i] + (bottom[i] - top[i]) * f) for i in range(3)))
    return col.resize((S, S))


def sync_arc(draw, cx, cy, radius, width, color, start, end):
    box = [cx - radius, cy - radius, cx + radius, cy + radius]
    draw.arc(box, start, end, fill=color, width=width)
    a = math.radians(end)
    tip = (cx + radius * math.cos(a), cy + radius * math.sin(a))
    tangent = a + math.pi / 2
    head = width * 1.25
    p1 = (tip[0] + head * math.cos(a), tip[1] + head * math.sin(a))
    p2 = (tip[0] - head * math.cos(a), tip[1] - head * math.sin(a))
    apex = (tip[0] + head * 1.6 * math.cos(tangent), tip[1] + head * 1.6 * math.sin(tangent))
    draw.polygon([p1, apex, p2], fill=color)


def draw_icon(background, heart_color, arc_color, pulse_color):
    img = background.copy() if background else Image.new("RGB", (S, S), (0, 0, 0))
    draw = ImageDraw.Draw(img)
    cx, cy = S / 2, S / 2 + S * 0.02
    sync_arc(draw, cx, cy, S * 0.36, int(S * 0.045), arc_color, 195, 315)
    sync_arc(draw, cx, cy, S * 0.36, int(S * 0.045), arc_color, 15, 135)
    draw.polygon(heart_points(cx, cy - S * 0.01, S * 0.22), fill=heart_color)
    w = S * 0.165
    pulse = [
        (cx - w, cy), (cx - w * 0.35, cy), (cx - w * 0.15, cy - S * 0.08),
        (cx + w * 0.08, cy + S * 0.09), (cx + w * 0.3, cy), (cx + w, cy),
    ]
    draw.line(pulse, fill=pulse_color, width=int(S * 0.028), joint="curve")
    return img.resize((SIZE, SIZE), Image.LANCZOS)


def main(out_dir):
    out = Path(out_dir)
    teal, indigo = (20, 184, 166), (79, 70, 229)
    white = (255, 255, 255)
    default = draw_icon(vertical_gradient(teal, indigo), white, (255, 255, 255), indigo)
    dark = draw_icon(Image.new("RGB", (S, S), (12, 12, 20)), (45, 212, 191), (129, 140, 248), (12, 12, 20))
    tinted = draw_icon(Image.new("RGB", (S, S), (0, 0, 0)), (235, 235, 235), (160, 160, 160), (0, 0, 0))
    default.save(out / "HealthSyncIcon-Default-1024.png")
    dark.save(out / "HealthSyncIcon-Dark-1024.png")
    tinted.convert("L").convert("RGB").save(out / "HealthSyncIcon-Tinted-1024.png")


if __name__ == "__main__":
    main(sys.argv[1])
