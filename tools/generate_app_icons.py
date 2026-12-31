#!/usr/bin/env python3
"""Generate Your Cinema cross-platform app icons (Android Adaptive + Monochrome, macOS, Windows, Master).

Design: Warm Terracotta (#B34625) + Warm Paper Cream (#F7F6F3) + Cinema Ink (#1A1716)
matching AppTheme in lib/core/theme/app_theme.dart.
"""

from __future__ import annotations

import math
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent

TERRA = (179, 70, 37, 255)       # #B34625 AppTheme primary seed
TERRA_BACK = (212, 118, 88, 255) # #D47658 muted warm clay back ticket
CREAM = (247, 246, 243, 255)     # #F7F6F3 AppTheme surface
INK = (26, 23, 22, 255)          # #1A1716 deep warm charcoal

S = 2048  # 4x supersampling master resolution


def rounded_triangle_poly(
    cx: float,
    cy: float,
    radius: float,
    corner_r: float,
    steps_per_corner: int = 32,
) -> list[tuple[float, float]]:
    angles = [0.0, 2.0 * math.pi / 3.0, 4.0 * math.pi / 3.0]
    verts = [(cx + radius * math.cos(a), cy + radius * math.sin(a)) for a in angles]
    pts: list[tuple[float, float]] = []
    for i in range(3):
        p_prev = verts[(i - 1) % 3]
        p_curr = verts[i]
        p_next = verts[(i + 1) % 3]
        v1 = (p_prev[0] - p_curr[0], p_prev[1] - p_curr[1])
        v2 = (p_next[0] - p_curr[0], p_next[1] - p_curr[1])
        l1, l2 = math.hypot(*v1), math.hypot(*v2)
        u1, u2 = (v1[0] / l1, v1[1] / l1), (v2[0] / l2, v2[1] / l2)
        dist_along = corner_r * math.sqrt(3.0)
        t1 = (p_curr[0] + u1[0] * dist_along, p_curr[1] + u1[1] * dist_along)
        t2 = (p_curr[0] + u2[0] * dist_along, p_curr[1] + u2[1] * dist_along)
        bis = (u1[0] + u2[0], u1[1] + u2[1])
        bl = math.hypot(*bis)
        bu = (bis[0] / bl, bis[1] / bl)
        ac = (p_curr[0] + bu[0] * corner_r * 2.0, p_curr[1] + bu[1] * corner_r * 2.0)
        a1 = math.atan2(t1[1] - ac[1], t1[0] - ac[0])
        a2 = math.atan2(t2[1] - ac[1], t2[0] - ac[0])
        diff = (a2 - a1) % (2.0 * math.pi)
        if diff > math.pi:
            diff -= 2.0 * math.pi
        for s in range(steps_per_corner + 1):
            ang = a1 + diff * (s / steps_per_corner)
            pts.append(
                (ac[0] + corner_r * math.cos(ang), ac[1] + corner_r * math.sin(ang))
            )
    return pts


def draw_ticket_mask(
    size: int, w: float, h: float, r: float, notch_r: float, cx: float, cy: float
) -> Image.Image:
    m = Image.new("L", (size, size), 0)
    d = ImageDraw.Draw(m)
    x0, y0 = cx - w / 2.0, cy - h / 2.0
    x1, y1 = cx + w / 2.0, cy + h / 2.0
    d.rounded_rectangle([x0, y0, x1, y1], radius=r, fill=255)
    d.ellipse([x0 - notch_r, cy - notch_r, x0 + notch_r, cy + notch_r], fill=0)
    d.ellipse([x1 - notch_r, cy - notch_r, x1 + notch_r, cy + notch_r], fill=0)
    return m


def render_foreground(
    size: int = S,
    scale: float = 1.0,
    monochrome: bool = False,
    with_background: bool = False,
) -> Image.Image:
    """Render the layered cinema ticket mark cleanly at arbitrary scale."""
    bg = TERRA if with_background else (0, 0, 0, 0)
    img = Image.new("RGBA", (size, size), bg)
    d = ImageDraw.Draw(img)

    cx = size / 2.0
    cy_base = size / 2.0
    u = (size / 2048.0) * scale

    front_w, front_h = 1216 * u, 784 * u
    front_cy = cy_base + 44 * u
    back_w, back_h = 1044 * u, 160 * u
    # Back card neatly peeks above the top edge of the front ticket without overlapping perforations
    back_top = front_cy - front_h / 2.0 - 74 * u
    back_bottom = back_top + back_h

    if not monochrome:
        bx0, bx1 = cx - back_w / 2.0, cx + back_w / 2.0
        d.rounded_rectangle(
            [bx0, back_top, bx1, back_bottom],
            radius=96 * u,
            fill=TERRA_BACK,
        )

    mask = draw_ticket_mask(
        size,
        w=front_w,
        h=front_h,
        r=104 * u,
        notch_r=92 * u,
        cx=cx,
        cy=front_cy,
    )
    dm = ImageDraw.Draw(mask)

    # 3 crisp vertical capsule tear-line perforations
    perf_x = cx - 256 * u
    pw, ph = 38 * u, 92 * u
    for dy in (-196 * u, 0.0, 196 * u):
        dm.rounded_rectangle(
            [
                perf_x - pw / 2.0,
                front_cy + dy - ph / 2.0,
                perf_x + pw / 2.0,
                front_cy + dy + ph / 2.0,
            ],
            radius=pw / 2.0,
            fill=0,
        )

    # Optically centered play prism inside the right panel
    right_left = perf_x + 24 * u
    right_right = cx + front_w / 2.0 - 92 * u
    play_cx = (right_left + right_right) / 2.0 + 24 * u
    tri = rounded_triangle_poly(play_cx, front_cy, radius=218 * u, corner_r=36 * u)

    if monochrome:
        dm.polygon(tri, fill=0)
        fg = Image.new("RGBA", (size, size), (255, 255, 255, 255))
        img.paste(fg, (0, 0), mask)
    else:
        # Fill perforations cleanly with TERRA when transparent foreground is composited over TERRA
        fg = Image.new("RGBA", (size, size), CREAM)
        img.paste(fg, (0, 0), mask)
        d.polygon(tri, fill=INK)

    return img


def make_rounded_tile(
    master_full: Image.Image,
    out_size: int,
    inset_ratio: float = 0.0,
    corner_ratio: float = 0.225,
    with_shadow: bool = False,
) -> Image.Image:
    """Create a crisp rounded-square tile with optional Apple HIG drop shadow."""
    work = max(out_size * 2, 1024)
    tile_size = round(work * (1.0 - 2.0 * inset_ratio))
    offset = (work - tile_size) // 2
    radius = round(tile_size * corner_ratio)

    scaled = master_full.resize((tile_size, tile_size), Image.Resampling.LANCZOS)
    mask = Image.new("L", (tile_size, tile_size), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        [0, 0, tile_size - 1, tile_size - 1], radius=radius, fill=255
    )

    canvas = Image.new("RGBA", (work, work), (0, 0, 0, 0))
    if with_shadow:
        shadow_layer = Image.new("RGBA", (work, work), (0, 0, 0, 0))
        sd = ImageDraw.Draw(shadow_layer)
        sy_off = round(work * 0.014)
        sd.rounded_rectangle(
            [
                offset,
                offset + sy_off,
                offset + tile_size - 1,
                offset + tile_size - 1 + sy_off,
            ],
            radius=radius,
            fill=(18, 10, 6, 62),
        )
        shadow_layer = shadow_layer.filter(ImageFilter.GaussianBlur(round(work * 0.018)))
        canvas.alpha_composite(shadow_layer)

    tile = Image.new("RGBA", (tile_size, tile_size), (0, 0, 0, 0))
    tile.paste(scaled, (0, 0), mask)
    canvas.alpha_composite(tile, (offset, offset))
    return canvas.resize((out_size, out_size), Image.Resampling.LANCZOS)


def main() -> None:
    master_full = render_foreground(S, scale=1.0, monochrome=False, with_background=True)
    adaptive_fg = render_foreground(
        S, scale=72.0 / 108.0, monochrome=False, with_background=False
    )
    adaptive_mono = render_foreground(
        S, scale=72.0 / 108.0, monochrome=True, with_background=False
    )

    # 1. Master assets (for README / in-app About sheet)
    icon_dir = ROOT / "assets" / "icon"
    icon_dir.mkdir(parents=True, exist_ok=True)
    master_full.resize((1024, 1024), Image.Resampling.LANCZOS).save(
        icon_dir / "app_icon.png"
    )
    make_rounded_tile(master_full, 512, inset_ratio=0.0, corner_ratio=0.225).save(
        icon_dir / "app_icon_rounded.png"
    )

    # 2. Android legacy mipmaps + Adaptive foreground + Material You monochrome
    res_dir = ROOT / "android" / "app" / "src" / "main" / "res"
    android_densities = {
        "mipmap-mdpi": (48, 108),
        "mipmap-hdpi": (72, 162),
        "mipmap-xhdpi": (96, 216),
        "mipmap-xxhdpi": (144, 324),
        "mipmap-xxxhdpi": (192, 432),
    }
    for folder, (legacy_px, adaptive_px) in android_densities.items():
        target = res_dir / folder
        target.mkdir(parents=True, exist_ok=True)
        make_rounded_tile(
            master_full, legacy_px, inset_ratio=0.04, corner_ratio=0.22
        ).save(target / "ic_launcher.png")
        adaptive_fg.resize((adaptive_px, adaptive_px), Image.Resampling.LANCZOS).save(
            target / "ic_launcher_foreground.png"
        )
        adaptive_mono.resize((adaptive_px, adaptive_px), Image.Resampling.LANCZOS).save(
            target / "ic_launcher_monochrome.png"
        )

    # 3. macOS AppIcon.appiconset (Apple HIG 80.5% tile + subtle dock contact shadow)
    mac_dir = (
        ROOT / "macos" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
    )
    for px in (16, 32, 64, 128, 256, 512, 1024):
        make_rounded_tile(
            master_full,
            px,
            inset_ratio=0.0975 if px >= 32 else 0.06,
            corner_ratio=0.225,
            with_shadow=px >= 32,
        ).save(mac_dir / f"app_icon_{px}.png")

    # 4. Windows multi-resolution app_icon.ico
    win_ico = ROOT / "windows" / "runner" / "resources" / "app_icon.ico"
    win_base = make_rounded_tile(
        master_full, 256, inset_ratio=0.04, corner_ratio=0.22
    )
    win_base.save(
        win_ico,
        format="ICO",
        sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)],
    )

    print("Generated all icons successfully.")


if __name__ == "__main__":
    main()
