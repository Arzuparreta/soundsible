#!/usr/bin/env python3
"""Generate all Soundsible branding SVGs and derived raster icons from one inherited source.

Every variant (square app icon, rounded icon, circular icon, transparent mark,
Pride rainbow alt, and the Soundsible Classic icon) inherits the exact same geometry primitives from
``branding/components.json`` and the Glacier Slate material palette.

Requires ``rsvg-convert`` (librsvg) and Pillow (``PIL``).
"""

from __future__ import annotations

import json
import shutil
import subprocess
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
COMPONENTS_PATH = ROOT / "branding" / "components.json"

# Glacier Slate (Pizarra Glacial) material palette
GLACIER_PALETTE = {
    "field_hi": "#dde9fa",
    "field_mid": "#8ba8d6",
    "field_lo": "#4c648f",
    "corner_hi": "#566e99",
    "corner_lo": "#2e3e5e",
    "disc_hi": "#1e222b",
    "disc_mid": "#13161d",
    "disc_lo": "#0b0c10",
    "front_hi": "#f6f8fc",
    "front_mid": "#e2e7f0",
    "front_lo": "#c2cbd9",
    "fdepth": "#050609",
    "back_hi": "#171a22",
    "back_lo": "#090a0e",
    "bdepth_hi": "#6782b0",
    "bdepth_lo": "#3c5075",
    "wash": "#a8c5f2",
    "wash_op": 0.28,
    "rim_col": "#d6e5ff",
    "disc_rim": 0.20,
    "grain": 0.048,
}

# Soundsible Classic: the app icon on an ivory field with a five-line staff behind
# the disc, brass depth edges and a cream front S.
CLASSIC_PALETTE = {
    **GLACIER_PALETTE,
    "field_hi": "#fbf6ea",
    "field_mid": "#e6d9bd",
    "field_lo": "#b49d74",
    "corner_hi": "#8a7350",
    "corner_lo": "#4f4029",
    "front_hi": "#fffdf7",
    "front_mid": "#f1e9d8",
    "front_lo": "#cfc1a3",
    "bdepth_hi": "#c9a564",
    "bdepth_lo": "#7d6236",
    "wash": "#fff4dc",
    "wash_op": 0.32,
    "rim_col": "#fff3d6",
    "staff": "#3a2e1c",
    "staff_op": 0.5,
}

PRIDE_STRIPES = (
    (0.0, 86.0, "#e53935"),
    (85.3, 86.0, "#fb8c00"),
    (170.6, 86.0, "#fdd835"),
    (256.0, 86.0, "#43a047"),
    (341.3, 86.0, "#1e88e5"),
    (426.6, 86.0, "#8e24aa"),
)


def load_components() -> dict:
    return json.loads(COMPONENTS_PATH.read_text(encoding="utf-8"))


def build_svg(
    paths: dict[str, str],
    *,
    mode: str = "app",
    rx: float = 0.0,
    palette: dict = GLACIER_PALETTE,
) -> str:
    """Build a self-contained SVG from the inherited primitives.

    mode:
      - ``"app"``: Glacier Slate background + lifted obsidian disc + sculpted SS mark.
      - ``"alt"``: Pride rainbow background + inherited obsidian disc + sculpted SS mark.
      - ``"mark"``: Transparent backgroundless sculpted SS mark only.

    A palette with a ``staff`` colour draws a five-line staff across the app
    field, behind the disc.
    """
    p = palette
    defs: list[str] = []
    body: list[str] = []

    if rx > 0:
        defs.append(f'<clipPath id="tile"><rect width="512" height="512" rx="{rx}"/></clipPath>')
    else:
        defs.append('<clipPath id="tile"><rect width="512" height="512"/></clipPath>')

    # Shared letter material gradients (inherited by app, alt, and transparent mark).
    # Standalone transparent mark uses the Glacier Slate blue on the front S so it stays
    # legible on both light and dark surfaces without the obsidian disc behind it.
    front_hi = "#a4bee6" if mode == "mark" else p["front_hi"]
    front_mid = p["field_mid"] if mode == "mark" else p["front_mid"]
    front_lo = "#5772a0" if mode == "mark" else p["front_lo"]
    defs.append(
        f'<linearGradient id="front_face" gradientUnits="userSpaceOnUse" x1="110" y1="160" x2="270" y2="450">'
        f'<stop offset="0" stop-color="{front_hi}"/>'
        f'<stop offset="0.55" stop-color="{front_mid}"/>'
        f'<stop offset="1" stop-color="{front_lo}"/>'
        f"</linearGradient>"
    )
    defs.append(
        f'<linearGradient id="bdepth_g" gradientUnits="userSpaceOnUse" x1="210" y1="60" x2="410" y2="340">'
        f'<stop offset="0" stop-color="{p["bdepth_hi"]}"/>'
        f'<stop offset="1" stop-color="{p["bdepth_lo"]}"/>'
        f"</linearGradient>"
    )
    defs.append(
        f'<linearGradient id="back_face" gradientUnits="userSpaceOnUse" x1="230" y1="45" x2="410" y2="320">'
        f'<stop offset="0" stop-color="{p["back_hi"]}"/>'
        f'<stop offset="1" stop-color="{p["back_lo"]}"/>'
        f"</linearGradient>"
    )
    defs.append(
        '<linearGradient id="gloss" x1="0" y1="0" x2="0.3" y2="1">'
        '<stop offset="0" stop-color="#ffffff" stop-opacity="0.16"/>'
        '<stop offset="0.45" stop-color="#ffffff" stop-opacity="0.02"/>'
        '<stop offset="1" stop-color="#ffffff" stop-opacity="0"/>'
        "</linearGradient>"
    )
    defs.append(
        '<filter id="soft_let" x="-30%" y="-30%" width="160%" height="160%">'
        '<feGaussianBlur stdDeviation="7.5"/>'
        "</filter>"
    )

    if mode in ("app", "alt"):
        defs.append(
            f'<radialGradient id="disc" gradientUnits="userSpaceOnUse" cx="290" cy="140" r="390">'
            f'<stop offset="0" stop-color="{p["disc_hi"]}"/>'
            f'<stop offset="0.65" stop-color="{p["disc_mid"]}"/>'
            f'<stop offset="1" stop-color="{p["disc_lo"]}"/>'
            f"</radialGradient>"
        )
        defs.append(
            '<linearGradient id="veil" x1="0" y1="0" x2="0" y2="1">'
            '<stop offset="0" stop-color="#05070c" stop-opacity="0"/>'
            '<stop offset="0.6" stop-color="#05070c" stop-opacity="0.06"/>'
            '<stop offset="1" stop-color="#04060b" stop-opacity="0.30"/>'
            "</linearGradient>"
        )
        defs.append(
            '<filter id="soft_disc" x="-30%" y="-30%" width="160%" height="160%">'
            '<feGaussianBlur stdDeviation="16"/>'
            "</filter>"
        )
        defs.append(
            '<filter id="grain" x="0" y="0" width="100%" height="100%">'
            '<feTurbulence type="fractalNoise" baseFrequency="0.85" numOctaves="2" stitchTiles="stitch"/>'
            '<feColorMatrix values="0 0 0 0 1  0 0 0 0 1  0 0 0 0 1  0 0 0 0.45 0"/>'
            "</filter>"
        )

    if mode == "app":
        defs.append(
            f'<radialGradient id="field" gradientUnits="userSpaceOnUse" cx="385" cy="82" r="460">'
            f'<stop offset="0" stop-color="{p["field_hi"]}"/>'
            f'<stop offset="0.48" stop-color="{p["field_mid"]}"/>'
            f'<stop offset="1" stop-color="{p["field_lo"]}"/>'
            f"</radialGradient>"
        )
        defs.append(
            f'<linearGradient id="corner" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="512" y2="512">'
            f'<stop offset="0" stop-color="{p["corner_hi"]}"/>'
            f'<stop offset="1" stop-color="{p["corner_lo"]}"/>'
            f"</linearGradient>"
        )
        defs.append(
            f'<radialGradient id="wash" cx="0.74" cy="0.16" r="0.72">'
            f'<stop offset="0" stop-color="{p["wash"]}" stop-opacity="{p["wash_op"]}"/>'
            f'<stop offset="0.65" stop-color="{p["wash"]}" stop-opacity="0"/>'
            f"</radialGradient>"
        )
        body.append('<rect width="512" height="512" fill="url(#field)"/>')
        body.append(f'<path d="{paths["base"]}" fill="url(#corner)"/>')
        if "staff" in p:
            for line in range(5):
                y = 128 + line * 64
                body.append(
                    f'<rect x="0" y="{y - 2.2:.1f}" width="512" height="4.4" '
                    f'fill="{p["staff"]}" opacity="{p["staff_op"]}"/>'
                )
    elif mode == "alt":
        for y, h, color in PRIDE_STRIPES:
            body.append(f'<rect x="0" y="{y}" width="512" height="{h}" fill="{color}"/>')

    if mode in ("app", "alt"):
        rim_col = p["rim_col"] if mode == "app" else "#ffffff"
        body.append(
            f'<path d="{paths["dark"]}" fill="#020408" opacity="0.62" '
            f'filter="url(#soft_disc)" transform="translate(0,14)"/>'
        )
        body.append(f'<path d="{paths["dark"]}" fill="url(#disc)"/>')
        body.append(
            f'<path d="{paths["dark"]}" fill="none" stroke="{rim_col}" '
            f'stroke-opacity="{p["disc_rim"]}" stroke-width="2.2"/>'
        )
        if mode == "app":
            body.append('<rect width="512" height="512" fill="url(#wash)"/>')

    # Inherited sculpted SS + music note monogram
    if mode in ("app", "alt"):
        body.append(
            f'<path d="{paths["front"]}" fill="#000000" opacity="0.58" '
            f'filter="url(#soft_let)" transform="translate(-5,15)"/>'
        )
    body.append(f'<path d="{paths["fdepth"]}" fill="{p["fdepth"]}"/>')
    body.append(f'<path d="{paths["front"]}" fill="url(#front_face)"/>')
    if mode in ("app", "alt"):
        body.append(
            f'<path d="{paths["front"]}" fill="none" stroke="#ffffff" '
            f'stroke-opacity="0.22" stroke-width="1.2"/>'
        )
        body.append(
            f'<path d="{paths["back"]}" fill="#02050c" opacity="0.46" '
            f'filter="url(#soft_let)" transform="translate(-5,15)"/>'
        )
    body.append(f'<path d="{paths["bdepth"]}" fill="url(#bdepth_g)"/>')
    body.append(f'<path d="{paths["back"]}" fill="url(#back_face)"/>')
    body.append(f'<path d="{paths["hdepth"]}" fill="url(#bdepth_g)"/>')
    body.append(f'<path d="{paths["head"]}" fill="url(#back_face)"/>')
    body.append(f'<path d="{paths["back"]}" fill="url(#gloss)"/>')
    body.append(f'<path d="{paths["head"]}" fill="url(#gloss)"/>')

    if mode in ("app", "alt"):
        rim_col = p["rim_col"] if mode == "app" else "#ffffff"
        body.append('<rect width="512" height="512" fill="url(#veil)"/>')
        body.append(f'<rect width="512" height="512" filter="url(#grain)" opacity="{p["grain"]}"/>')
        if rx > 0:
            body.append(
                f'<rect x="1" y="1" width="510" height="510" rx="{rx - 1:.1f}" '
                f'fill="none" stroke="{rim_col}" stroke-opacity="0.16" stroke-width="2"/>'
            )

    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="512" height="512">\n'
        f'  <defs>{"".join(defs)}</defs>\n'
        f'  <g clip-path="url(#tile)">{"".join(body)}</g>\n'
        "</svg>\n"
    )


def render_png(svg_path: Path, out_path: Path, size: int, *, opaque: bool = False) -> None:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        ["rsvg-convert", "-w", str(size), "-h", str(size), str(svg_path), "-o", str(out_path)],
        check=True,
    )
    if opaque:
        img = Image.open(out_path).convert("RGB")
        img.save(out_path, format="PNG", optimize=True)


def compute_placeholder_rgb(icon_192: Path) -> list[str]:
    """Compute the 4x4 nearest-neighbor 24x24 RGB fingerprint matching artworkPalette.ts."""
    img = Image.open(icon_192).convert("RGBA")
    small = img.resize((24, 24), Image.Resampling.NEAREST)
    px = small.load()
    result: list[str] = []
    for idx in range(16):
        bx = (idx % 4) * 6
        by = (idx // 4) * 6
        sums = [0, 0, 0]
        for dy in range(6):
            for dx in range(6):
                r, g, b, _ = px[bx + dx, by + dy]
                sums[0] += r
                sums[1] += g
                sums[2] += b
        avg = [round(s / 36) for s in sums]
        result.append(f"{avg[0]:02x}{avg[1]:02x}{avg[2]:02x}")
    return result


def main() -> None:
    data = load_components()
    paths = data["paths"]
    rx = float(data["roundedRadius"])

    branding = ROOT / "branding"
    pub_icons = ROOT / "ui_web" / "public" / "icons"
    asset_icons = ROOT / "ui_web" / "assets" / "icons"

    # 1. Canonical inherited SVGs
    svg_files = {
        branding / "logo-app.svg": build_svg(paths, mode="app", rx=0.0),
        branding / "logo-app-rounded.svg": build_svg(paths, mode="app", rx=rx),
        branding / "logo-app-round.svg": build_svg(paths, mode="app", rx=256.0),
        branding / "logo-app-alt.svg": build_svg(paths, mode="alt", rx=0.0),
        branding / "logo-app-alt-rounded.svg": build_svg(paths, mode="alt", rx=rx),
        branding / "logo-app-alt-round.svg": build_svg(paths, mode="alt", rx=256.0),
        branding / "logo-mark.svg": build_svg(paths, mode="mark", rx=0.0),
        branding / "logo-classic.svg": build_svg(paths, mode="app", rx=0.0, palette=CLASSIC_PALETTE),
        branding / "logo-classic-rounded.svg": build_svg(paths, mode="app", rx=rx, palette=CLASSIC_PALETTE),
    }
    for path, content in svg_files.items():
        path.write_text(content, encoding="utf-8")

    # Keep web SVG copies in sync
    for name in ("logo-mark.svg", "logo-app.svg", "logo-app-rounded.svg"):
        shutil.copy2(branding / name, pub_icons / name)
    shutil.copy2(branding / "logo-mark.svg", asset_icons / "logo-mark.svg")
    shutil.copy2(branding / "logo-classic-rounded.svg", pub_icons / "classic-icon.svg")

    # 2. Branding PNGs (all true PNGs, zero JPEG-with-.png-extension)
    render_png(branding / "logo-app.svg", branding / "logo-app.png", 1024, opaque=True)
    render_png(branding / "logo-app-rounded.svg", branding / "logo-app-rounded.png", 512)
    render_png(branding / "logo-app-round.svg", branding / "logo-app-round.png", 1024)
    render_png(branding / "logo-app.svg", branding / "logo_con_fondo.png", 512, opaque=True)

    # Pride rainbow alt PNGs (square, rounded, and circular ready for Android/web switching)
    render_png(branding / "logo-app-alt.svg", branding / "logo-app-alt.png", 1024, opaque=True)
    render_png(branding / "logo-app-alt-rounded.svg", branding / "logo-app-alt-rounded.png", 512)
    render_png(branding / "logo-app-alt-round.svg", branding / "logo-app-alt-round.png", 1024)

    # 3. Web icons (public + assets)
    render_png(branding / "logo-app.svg", pub_icons / "icon-192.png", 192, opaque=True)
    render_png(branding / "logo-app.svg", pub_icons / "icon-512.png", 512, opaque=True)
    render_png(branding / "logo-app.svg", pub_icons / "apple-touch-icon.png", 180, opaque=True)

    # Soundsible Classic web icons
    render_png(branding / "logo-classic.svg", pub_icons / "classic-icon-192.png", 192, opaque=True)
    render_png(branding / "logo-classic.svg", pub_icons / "classic-icon-512.png", 512, opaque=True)
    render_png(branding / "logo-classic.svg", pub_icons / "classic-apple-touch-icon.png", 180, opaque=True)

    for name in ("icon-192.png", "icon-512.png", "apple-touch-icon.png"):
        shutil.copy2(pub_icons / name, asset_icons / name)
    shutil.copy2(pub_icons / "icon-192.png", asset_icons / "icon-192-placeholder.png")
    shutil.copy2(pub_icons / "icon-512.png", asset_icons / "icon-512-placeholder.png")
    render_png(branding / "logo-mark.svg", asset_icons / "logo_sin_fondo.png", 512)

    # Web Pride alt icons
    render_png(branding / "logo-app-alt.svg", asset_icons / "icon-alt-192.png", 192, opaque=True)
    render_png(branding / "logo-app-alt.svg", asset_icons / "icon-alt-512.png", 512, opaque=True)
    render_png(branding / "logo-app-alt.svg", asset_icons / "apple-touch-icon-alt.png", 180, opaque=True)

    # 4. Android launcher icons (primary + Pride alt)
    android_drawable = ROOT / "android" / "app" / "src" / "main" / "res" / "drawable"
    render_png(branding / "logo-app.svg", android_drawable / "ic_launcher.png", 512, opaque=True)
    render_png(branding / "logo-app-alt.svg", android_drawable / "ic_launcher_alt.png", 512, opaque=True)

    # 5. iOS AppIcon (App Store requires opaque 1024x1024 RGB PNG)
    ios_icon = ROOT / "ios" / "App" / "Resources" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon-1024.png"
    render_png(branding / "logo-app.svg", ios_icon, 1024, opaque=True)

    fingerprint = compute_placeholder_rgb(asset_icons / "icon-192.png")
    print("Generated all branding SVGs and raster assets.")
    print("PLACEHOLDER_RGB:", json.dumps(fingerprint))


if __name__ == "__main__":
    main()
