"""Generate the NETCAT macOS app icon (Resources/AppIcon.png and Resources/AppIcon.icns).

Setup & run:
    python3 -m venv .venv-icon && .venv-icon/bin/pip install Pillow
    .venv-icon/bin/python scripts/make_icon.py
"""

import math
import subprocess
import tempfile
from pathlib import Path
from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
RESOURCES = ROOT / "Resources"
PNG_OUT = RESOURCES / "AppIcon.png"
ICNS_OUT = RESOURCES / "AppIcon.icns"

# All geometry is authored in 1024px coordinates and supersampled 2x to 2048px.
BASE = 1024
SCALE = 2
SIZE = BASE * SCALE

ICONSET_SIZES = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]


def s(v):
    return v * SCALE


def superellipse_points(cx, cy, rx, ry, n=5.0, steps_per_octant=180):
    """Exact continuous-curvature squircle (Apple Big Sur+ style) polygon points."""
    half = 2.0 ** (-1.0 / n)
    q1 = []
    for i in range(steps_per_octant):
        x = half * (i / steps_per_octant)
        y = (1.0 - x**n) ** (1.0 / n)
        q1.append((x, y))
    for i in range(steps_per_octant + 1):
        y = half * (1.0 - i / steps_per_octant)
        x = (1.0 - y**n) ** (1.0 / n)
        q1.append((x, y))

    pts = []
    for x, y in q1:
        pts.append((cx + rx * x, cy - ry * y))
    for x, y in reversed(q1):
        pts.append((cx + rx * x, cy + ry * y))
    for x, y in q1:
        pts.append((cx - rx * x, cy + ry * y))
    for x, y in reversed(q1):
        pts.append((cx - rx * x, cy - ry * y))
    return pts


def cubic_bezier(p0, p1, p2, p3, steps=48):
    pts = []
    for i in range(steps + 1):
        t = i / steps
        mt = 1.0 - t
        x = mt**3 * p0[0] + 3 * mt**2 * t * p1[0] + 3 * mt * t**2 * p2[0] + t**3 * p3[0]
        y = mt**3 * p0[1] + 3 * mt**2 * t * p1[1] + 3 * mt * t**2 * p2[1] + t**3 * p3[1]
        pts.append((x, y))
    return pts


def lerp_color(stops, t):
    t = max(0.0, min(1.0, t))
    for i in range(len(stops) - 1):
        t0, c0 = stops[i]
        t1, c1 = stops[i + 1]
        if t <= t1:
            u = (t - t0) / (t1 - t0) if t1 > t0 else 0.0
            return tuple(int(round(c0[k] + (c1[k] - c0[k]) * u)) for k in range(3))
    return stops[-1][1]


def make_tile_gradient(size):
    """Rich diagonal gradient from deep indigo top-left to vivid blue/teal bottom-right."""
    # Compute at 512px and smoothly upscale (indistinguishable for smooth gradients).
    gsize = 512
    stops = [
        (0.00, (21, 25, 70)),     # #151946 deep indigo/navy
        (0.34, (27, 68, 184)),    # #1B44B8 rich cobalt
        (0.68, (22, 138, 229)),   # #168AE5 vivid azure
        (1.00, (0, 198, 168)),    # #00C6A8 vibrant teal
    ]
    buf = bytearray(gsize * gsize * 4)
    lo, hi = 100.0 / 1024.0, 924.0 / 1024.0
    span = hi - lo
    idx = 0
    for y in range(gsize):
        ny = (y / (gsize - 1) - lo) / span
        for x in range(gsize):
            nx = (x / (gsize - 1) - lo) / span
            t = 0.48 * nx + 0.52 * ny
            r, g, b = lerp_color(stops, t)

            # Subtle top ambient sheen for macOS glass/enamel depth
            dx = nx - 0.5
            dy = ny - 0.02
            dist2 = dx * dx * 1.5 + dy * dy * 2.6
            sheen = max(0.0, 1.0 - dist2) ** 2 * 0.11
            r = min(255, int(r + (255 - r) * sheen))
            g = min(255, int(g + (255 - g) * sheen))
            b = min(255, int(b + (255 - b) * sheen))

            buf[idx] = r
            buf[idx + 1] = g
            buf[idx + 2] = b
            buf[idx + 3] = 255
            idx += 4

    grad = Image.frombytes("RGBA", (gsize, gsize), bytes(buf))
    return grad.resize((size, size), Image.Resampling.BICUBIC)


def cat_head_polygon(cx, cy):
    """Minimal geometric friendly cat head silhouette (right half mirrored to left)."""
    # Smooth convex crown -> sculpted rounded-tip feline ears -> rounded oval cheeks & chin.
    segments = [
        # Gentle convex forehead arch from crown center to inner ear fillet
        ((0, -112), (26, -112), (48, -110), (66, -106)),
        # Smooth continuous fillet rising into the inner ear edge
        ((66, -106), (84, -102), (104, -144), (134, -196)),
        # Softly rounded pointed ear tip
        ((134, -196), (146, -217), (168, -208), (173, -180)),
        # Outer ear sweeping gently outward into upper cheek
        ((173, -180), (178, -150), (185, -94), (190, -34)),
        # Full rounded cheek (widest around eye/whisker midline, curving cleanly inward)
        ((190, -34), (196, 26), (190, 92), (154, 134)),
        # Smoothly tapered oval jaw into friendly rounded chin
        ((154, 134), (118, 174), (62, 182), (0, 182)),
    ]
    right = []
    for seg in segments:
        pts = cubic_bezier(*seg, steps=48)
        right.extend(pts if not right else pts[1:])

    left = [(-x, y) for x, y in reversed(right[1:-1])]
    full = right + left
    return [(s(cx + x), s(cy + y)) for x, y in full]


def thick_arc_polygon(cx, cy, radius, thickness, deg_start, deg_end, arc_steps=64, cap_steps=18):
    """Exact rounded-cap circular arc as a smooth filled polygon (in 1024px coords -> scaled)."""
    half_t = thickness / 2.0
    r_out = radius + half_t
    r_in = radius - half_t
    a0 = math.radians(deg_start)
    a1 = math.radians(deg_end)

    pts = []
    for i in range(arc_steps + 1):
        a = a0 + (a1 - a0) * (i / arc_steps)
        pts.append((cx + r_out * math.cos(a), cy + r_out * math.sin(a)))

    cap1_cx = cx + radius * math.cos(a1)
    cap1_cy = cy + radius * math.sin(a1)
    for i in range(1, cap_steps):
        ca = a1 + math.pi * (i / cap_steps)
        pts.append((cap1_cx + half_t * math.cos(ca), cap1_cy + half_t * math.sin(ca)))

    for i in range(arc_steps + 1):
        a = a1 - (a1 - a0) * (i / arc_steps)
        pts.append((cx + r_in * math.cos(a), cy + r_in * math.sin(a)))

    cap0_cx = cx + radius * math.cos(a0)
    cap0_cy = cy + radius * math.sin(a0)
    for i in range(1, cap_steps):
        ca = a0 + math.pi + math.pi * (i / cap_steps)
        pts.append((cap0_cx + half_t * math.cos(ca), cap0_cy + half_t * math.sin(ca)))

    return [(s(x), s(y)) for x, y in pts]


def draw_rounded_segment(draw, p0, p1, width, fill=255):
    """Draw a thick line segment with exact circular end caps (in 1024px coords)."""
    x0, y0 = s(p0[0]), s(p0[1])
    x1, y1 = s(p1[0]), s(p1[1])
    r = s(width / 2.0)
    dx, dy = x1 - x0, y1 - y0
    length = math.hypot(dx, dy)
    if length > 0:
        nx, ny = -dy / length * r, dx / length * r
        draw.polygon(
            [(x0 + nx, y0 + ny), (x1 + nx, y1 + ny), (x1 - nx, y1 - ny), (x0 - nx, y0 - ny)],
            fill=fill,
        )
    draw.ellipse((x0 - r, y0 - r, x0 + r, y0 + r), fill=fill)
    draw.ellipse((x1 - r, y1 - r, x1 + r, y1 + r), fill=fill)


def draw_arrow_eye(mask_draw, cx, cy, direction):
    """Draw a bold, rounded up (-1) or down (+1) arrow cut-out eye (in 1024px coords)."""
    stroke = 21.0
    stem_half = 31.0
    wing_x = 29.0
    wing_y_off = 26.0

    tip = (cx, cy + direction * stem_half)
    tail = (cx, cy - direction * stem_half)
    left_wing = (cx - wing_x, cy + direction * (stem_half - wing_y_off))
    right_wing = (cx + wing_x, cy + direction * (stem_half - wing_y_off))

    draw_rounded_segment(mask_draw, tail, tip, stroke, fill=255)
    draw_rounded_segment(mask_draw, left_wing, tip, stroke, fill=255)
    draw_rounded_segment(mask_draw, right_wing, tip, stroke, fill=255)


def render_master():
    """Render the 2048x2048 supersampled RGBA master image."""
    canvas = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))

    tile_cx, tile_cy = 512.0, 512.0
    tile_half = 412.0  # 824x824 tile inside 1024 canvas (100px margin)

    # 1. Squircle mask
    squircle_pts = superellipse_points(s(tile_cx), s(tile_cy), s(tile_half), s(tile_half), n=5.0)
    tile_mask = Image.new("L", (SIZE, SIZE), 0)
    ImageDraw.Draw(tile_mask).polygon(squircle_pts, fill=255)

    # 2. Soft Big Sur+ drop shadow below the tile (kept cleanly inside the 100px margin)
    for dy, blur, alpha in [(20, 26, 84), (7, 10, 52)]:
        sh_mask = Image.new("L", (SIZE, SIZE), 0)
        sh_pts = superellipse_points(s(tile_cx), s(tile_cy + dy), s(tile_half), s(tile_half), n=5.0)
        ImageDraw.Draw(sh_mask).polygon(sh_pts, fill=alpha)
        sh_mask = sh_mask.filter(ImageFilter.GaussianBlur(radius=s(blur)))
        shadow_layer = Image.new("RGBA", (SIZE, SIZE), (8, 12, 36, 255))
        shadow_layer.putalpha(sh_mask)
        canvas = Image.alpha_composite(canvas, shadow_layer)

    # 3. Gradient tile with fine top specular highlight and subtle bottom depth
    tile = make_tile_gradient(SIZE)

    rim_shifted = ImageChops.offset(tile_mask, 0, int(s(2)))
    rim_mask = ImageChops.subtract(tile_mask, rim_shifted)
    rim_mask = rim_mask.filter(ImageFilter.GaussianBlur(radius=s(0.9)))
    rim_mask = ImageChops.multiply(rim_mask, tile_mask)
    rim_layer = Image.new("RGBA", (SIZE, SIZE), (255, 255, 255, 68))
    rim_layer.putalpha(ImageChops.multiply(rim_mask, rim_layer.split()[3]))
    tile = Image.alpha_composite(tile, rim_layer)

    bot_shifted = ImageChops.offset(tile_mask, 0, -int(s(2.5)))
    bot_mask = ImageChops.subtract(tile_mask, bot_shifted)
    bot_mask = bot_mask.filter(ImageFilter.GaussianBlur(radius=s(1.2)))
    bot_mask = ImageChops.multiply(bot_mask, tile_mask)
    bot_layer = Image.new("RGBA", (SIZE, SIZE), (6, 12, 36, 52))
    bot_layer.putalpha(ImageChops.multiply(bot_mask, bot_layer.split()[3]))
    tile = Image.alpha_composite(tile, bot_layer)

    tile.putalpha(tile_mask)
    canvas = Image.alpha_composite(canvas, tile)

    # 4. Centered motif: white cat head + cut-out ↑/↓ eyes + radiating Wi-Fi whisker arcs
    motif_cx, motif_cy = 512.0, 514.0

    cat_mask = Image.new("L", (SIZE, SIZE), 0)
    ImageDraw.Draw(cat_mask).polygon(cat_head_polygon(motif_cx, motif_cy), fill=255)

    # Cut out eyes (left = ↑ upload, right = ↓ download) so the gradient shines through
    eyes_mask = Image.new("L", (SIZE, SIZE), 0)
    eyes_draw = ImageDraw.Draw(eyes_mask)
    eye_y = motif_cy + 26.0
    eye_dx = 74.0
    draw_arrow_eye(eyes_draw, motif_cx - eye_dx, eye_y, direction=-1)  # ↑
    draw_arrow_eye(eyes_draw, motif_cx + eye_dx, eye_y, direction=+1)  # ↓
    cat_mask = ImageChops.subtract(cat_mask, eyes_mask)

    motif = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    cat_layer = Image.new("RGBA", (SIZE, SIZE), (255, 255, 255, 255))
    cat_layer.putalpha(cat_mask)
    motif = Image.alpha_composite(motif, cat_layer)

    # Two bold concentric Wi-Fi / signal arcs as whiskers on each side (crisp even at 32x32)
    arc_cy = motif_cy + 28.0
    arc_origin_dx = 82.0
    arc_half_angle = 30.0
    arc_thickness = 36.0
    arc_specs = [
        (164.0, 238),  # inner arc (~93% opacity)
        (236.0, 168),  # outer arc (~66% opacity)
    ]

    for radius, alpha in arc_specs:
        arc_mask = Image.new("L", (SIZE, SIZE), 0)
        arc_draw = ImageDraw.Draw(arc_mask)
        r_pts = thick_arc_polygon(
            motif_cx + arc_origin_dx, arc_cy, radius, arc_thickness,
            -arc_half_angle, arc_half_angle,
        )
        l_pts = thick_arc_polygon(
            motif_cx - arc_origin_dx, arc_cy, radius, arc_thickness,
            180.0 - arc_half_angle, 180.0 + arc_half_angle,
        )
        arc_draw.polygon(r_pts, fill=alpha)
        arc_draw.polygon(l_pts, fill=alpha)
        arc_layer = Image.new("RGBA", (SIZE, SIZE), (255, 255, 255, 255))
        arc_layer.putalpha(arc_mask)
        motif = Image.alpha_composite(motif, arc_layer)

    # Soft subtle drop shadow under motif (kept outside cut-out eyes so eyes stay vibrant)
    motif_alpha = motif.split()[3]
    motif_sh = ImageChops.offset(motif_alpha, 0, int(s(10)))
    motif_sh = motif_sh.filter(ImageFilter.GaussianBlur(radius=s(14)))
    motif_sh = motif_sh.point(lambda p: int(p * 0.24))
    motif_sh = ImageChops.multiply(motif_sh, tile_mask)
    motif_sh_layer = Image.new("RGBA", (SIZE, SIZE), (8, 16, 48, 255))
    motif_sh_layer.putalpha(motif_sh)

    canvas = Image.alpha_composite(canvas, motif_sh_layer)
    canvas = Image.alpha_composite(canvas, motif)
    return canvas


def main():
    RESOURCES.mkdir(parents=True, exist_ok=True)
    master = render_master()

    preview = master.resize((1024, 1024), Image.Resampling.LANCZOS)
    preview.save(PNG_OUT, format="PNG")

    with tempfile.TemporaryDirectory() as tmp:
        iconset = Path(tmp) / "AppIcon.iconset"
        iconset.mkdir()
        for filename, px in ICONSET_SIZES:
            resized = master.resize((px, px), Image.Resampling.LANCZOS)
            resized.save(iconset / filename, format="PNG")
        subprocess.run(
            ["/usr/bin/iconutil", "-c", "icns", str(iconset), "-o", str(ICNS_OUT)],
            check=True,
        )

    assert PNG_OUT.is_file() and Image.open(PNG_OUT).size == (1024, 1024)
    assert ICNS_OUT.is_file() and ICNS_OUT.stat().st_size > 0
    print(f"Wrote {PNG_OUT} and {ICNS_OUT}")


if __name__ == "__main__":
    main()
