#!/usr/bin/env python3
"""Generate the app icon sources (concept A: light bar + warm beam).

Usage: gen-app-icon.py <output-dir>

Writes three SVGs:
  app-icon.svg     1024 canvas, 824 body centred, Apple continuous-corner shape
  app-icon-32.svg  hand-tuned 32px variant (thicker bar, no texture)
  app-icon-16.svg  hand-tuned 16px variant

scripts/export-app-icon.sh turns them into AppIcon.appiconset and AppIcon.icns.
"""
import sys

out = sys.argv[1]


def squircle(x, y, w, h, r):
    """Continuous-curvature rounded rect (the UIBezierPath roundedRect shape)."""
    a, b, c, d, e, f, g = (1.52866498, 1.08849296, 0.86840694, 0.63149379,
                           0.07491139, 0.37282383, 0.16905956)
    n = lambda v: ("%.2f" % v).rstrip("0").rstrip(".")
    P = lambda px, py: f"{n(px)} {n(py)}"
    x1, y1 = x + w, y + h
    return "".join([
        f"M{P(x + a*r, y)}L{P(x1 - a*r, y)}",
        f"C{P(x1 - b*r, y)} {P(x1 - c*r, y)} {P(x1 - d*r, y + e*r)}",
        f"C{P(x1 - f*r, y + g*r)} {P(x1 - g*r, y + f*r)} {P(x1 - e*r, y + d*r)}",
        f"C{P(x1, y + c*r)} {P(x1, y + b*r)} {P(x1, y + a*r)}",
        f"L{P(x1, y1 - a*r)}",
        f"C{P(x1, y1 - b*r)} {P(x1, y1 - c*r)} {P(x1 - e*r, y1 - d*r)}",
        f"C{P(x1 - g*r, y1 - f*r)} {P(x1 - f*r, y1 - g*r)} {P(x1 - d*r, y1 - e*r)}",
        f"C{P(x1 - c*r, y1)} {P(x1 - b*r, y1)} {P(x1 - a*r, y1)}",
        f"L{P(x + a*r, y1)}",
        f"C{P(x + b*r, y1)} {P(x + c*r, y1)} {P(x + d*r, y1 - e*r)}",
        f"C{P(x + f*r, y1 - g*r)} {P(x + g*r, y1 - f*r)} {P(x + e*r, y1 - d*r)}",
        f"C{P(x, y1 - c*r)} {P(x, y1 - b*r)} {P(x, y1 - a*r)}",
        f"L{P(x, y + a*r)}",
        f"C{P(x, y + b*r)} {P(x, y + c*r)} {P(x + e*r, y + d*r)}",
        f"C{P(x + g*r, y + f*r)} {P(x + f*r, y + g*r)} {P(x + d*r, y + e*r)}",
        f"C{P(x + c*r, y)} {P(x + b*r, y)} {P(x + a*r, y)}z",
    ])


# Apple macOS grid: 1024 canvas, 824 body, corner radius 185.4.
BODY = squircle(100, 100, 824, 824, 185.4)

master = f'''<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>
    <linearGradient id="plate" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#34363C"/>
      <stop offset=".3" stop-color="#1D1E22"/>
      <stop offset="1" stop-color="#0C0D0F"/>
    </linearGradient>
    <linearGradient id="rim" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#FFF" stop-opacity=".34"/>
      <stop offset=".18" stop-color="#FFF" stop-opacity=".06"/>
      <stop offset="1" stop-color="#FFF" stop-opacity=".03"/>
    </linearGradient>
    <linearGradient id="beam" gradientUnits="userSpaceOnUse" x1="0" y1="432" x2="0" y2="924">
      <stop offset="0" stop-color="#FFEBC8" stop-opacity=".9"/>
      <stop offset=".3" stop-color="#FFDDAE" stop-opacity=".5"/>
      <stop offset=".7" stop-color="#F2BE85" stop-opacity=".2"/>
      <stop offset="1" stop-color="#E0A56C" stop-opacity=".05"/>
    </linearGradient>
    <radialGradient id="hot" gradientUnits="userSpaceOnUse" cx="512" cy="432" r="420" gradientTransform="translate(0 432) scale(1 .62) translate(0 -432)">
      <stop offset="0" stop-color="#FFF3DC" stop-opacity=".75"/>
      <stop offset=".55" stop-color="#FFE0B0" stop-opacity=".22"/>
      <stop offset="1" stop-color="#FFE0B0" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="metal" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#8E9299"/>
      <stop offset=".2" stop-color="#F1F2F4"/>
      <stop offset=".46" stop-color="#B4B8BE"/>
      <stop offset=".82" stop-color="#5B5F66"/>
      <stop offset="1" stop-color="#3E4147"/>
    </linearGradient>
    <linearGradient id="ends" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="#000" stop-opacity=".3"/>
      <stop offset=".05" stop-color="#000" stop-opacity="0"/>
      <stop offset=".95" stop-color="#000" stop-opacity="0"/>
      <stop offset="1" stop-color="#000" stop-opacity=".3"/>
    </linearGradient>
    <linearGradient id="clamp" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#D5D7DB"/>
      <stop offset="1" stop-color="#7C8087"/>
    </linearGradient>
    <clipPath id="body"><path d="{BODY}"/></clipPath>
    <filter id="shadow" x="-10%" y="-10%" width="120%" height="125%">
      <feGaussianBlur in="SourceAlpha" stdDeviation="10"/>
      <feOffset dy="10"/>
      <feComponentTransfer><feFuncA type="linear" slope=".3"/></feComponentTransfer>
    </filter>
    <filter id="soft" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="20"/></filter>
    <filter id="glow" x="-10%" y="-400%" width="120%" height="900%"><feGaussianBlur stdDeviation="12"/></filter>
    <filter id="brush" x="0" y="0" width="1" height="1">
      <feTurbulence type="fractalNoise" baseFrequency=".004 1.3" numOctaves="3" seed="11"/>
      <feColorMatrix type="matrix" values="0 0 0 0 1  0 0 0 0 1  0 0 0 0 1  .9 0 0 0 -.38"/>
    </filter>
  </defs>

  <!-- Template drop shadow -->
  <path d="{BODY}" filter="url(#shadow)"/>

  <g clip-path="url(#body)">
    <!-- Dark anodized plate -->
    <rect x="100" y="100" width="824" height="824" fill="url(#plate)"/>
    <!-- Beam: one light source, fading toward the bottom edge -->
    <path d="M236 432H788L972 960H52z" fill="url(#beam)" filter="url(#soft)"/>
    <path d="M236 432H788L972 960H52z" fill="url(#hot)" filter="url(#soft)"/>
    <!-- Brushed texture, over plate and beam alike -->
    <rect x="100" y="100" width="824" height="824" filter="url(#brush)" opacity=".07"/>
  </g>

  <!-- Clamp -->
  <rect x="452" y="322" width="120" height="60" rx="16" fill="url(#clamp)"/>
  <!-- Cylindrical bar -->
  <rect x="176" y="368" width="672" height="60" rx="30" fill="url(#metal)"/>
  <rect x="176" y="368" width="672" height="60" rx="30" fill="url(#ends)"/>
  <!-- Emitter -->
  <rect x="206" y="421" width="612" height="16" rx="8" fill="#FFE2B0" filter="url(#glow)"/>
  <rect x="206" y="422" width="612" height="13" rx="6.5" fill="#FFF8EA"/>

  <!-- Rim light -->
  <path d="{squircle(102, 102, 820, 820, 183.4)}" fill="none" stroke="url(#rim)" stroke-width="4"/>
</svg>
'''


def small(size, body, rx, bar, clamp, emit, beam_top, shadow):
    bx, bw = body
    x0, x1, y0, y1, br = bar
    cx0, cx1, cy0 = clamp
    ex0, ex1, eh = emit
    b0, b1 = beam_top
    end = bx + bw
    sh = (f'  <rect x="{bx}" y="{bx + shadow}" width="{bw}" height="{bw}" rx="{rx}" opacity=".28"/>\n'
          if shadow else "")
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 {size} {size}">
  <defs>
    <linearGradient id="plate" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#3A3C42"/>
      <stop offset="1" stop-color="#101114"/>
    </linearGradient>
    <linearGradient id="beam" gradientUnits="userSpaceOnUse" x1="0" y1="{y1}" x2="0" y2="{end}">
      <stop offset="0" stop-color="#FFE9C4" stop-opacity=".85"/>
      <stop offset="1" stop-color="#E0A56C" stop-opacity=".12"/>
    </linearGradient>
    <linearGradient id="metal" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#FFFFFF"/>
      <stop offset="1" stop-color="#A9ADB4"/>
    </linearGradient>
    <clipPath id="body"><rect x="{bx}" y="{bx}" width="{bw}" height="{bw}" rx="{rx}"/></clipPath>
  </defs>
{sh}  <g clip-path="url(#body)">
    <rect x="{bx}" y="{bx}" width="{bw}" height="{bw}" fill="url(#plate)"/>
    <path d="M{b0} {y1}H{b1}L{end} {end}H{bx}z" fill="url(#beam)"/>
  </g>
  <rect x="{cx0}" y="{cy0}" width="{cx1 - cx0}" height="{y0 - cy0 + 1}" fill="#B9BCC2"/>
  <rect x="{x0}" y="{y0}" width="{x1 - x0}" height="{y1 - y0}" rx="{br}" fill="url(#metal)"/>
  <rect x="{ex0}" y="{y1 - eh}" width="{ex1 - ex0}" height="{eh}" fill="#FFF6E0"/>
</svg>
'''


# Pixel-grid variants: every edge on a whole pixel.
icon32 = small(32, body=(3, 26), rx=5.9, bar=(6, 26, 11, 14, 1.5), clamp=(14, 18, 9),
               emit=(7, 25, 1), beam_top=(7, 25), shadow=1)
icon16 = small(16, body=(1, 14), rx=3.2, bar=(3, 13, 5, 7, 1), clamp=(7, 9, 4),
               emit=(3.5, 12.5, 0.5), beam_top=(3.5, 12.5), shadow=0)

for name, svg in (("app-icon.svg", master), ("app-icon-32.svg", icon32), ("app-icon-16.svg", icon16)):
    with open(f"{out}/{name}", "w") as fh:
        fh.write(svg)
