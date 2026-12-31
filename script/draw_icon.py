#!/usr/bin/env python3
"""Draws the app icon's layers: a game pad's cross, put together from four pieces like the tools in the app, around a pearl button.
Usage: script/draw_icon.py. It writes the layers and icon.json into Sources/App/Resources/GameTools.icon. Look at the result in Icon Composer."""
import json, math, os
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../Sources/App/Resources/GameTools.icon")
os.makedirs(os.path.join(out, "Assets"), exist_ok=True)
C, TILT, H = 512, 0.88, 92            # centre, how far it leans back, height of the pieces
CY = C - H / 2 + 4                    # the walls add to the bottom, so the top faces sit higher
HALF, LONG, GAP = 128, 364, 11        # half the arm's width, its length, half the seam between pieces
OUTER, INNER = 58, 26

def rounded(points, radii, n=14):
    """A polygon with round corners, as dense points."""
    path = []
    for i, (p, r) in enumerate(zip(points, radii)):
        a, b = points[i - 1], points[(i + 1) % len(points)]
        if r == 0: path.append(p); continue
        da, db = math.dist(p, a), math.dist(p, b)
        ua, ub = [(a[k] - p[k]) / da for k in (0, 1)], [(b[k] - p[k]) / db for k in (0, 1)]
        angle = math.acos(max(-1, min(1, ua[0] * ub[0] + ua[1] * ub[1])))
        t = r / math.tan(angle / 2)
        s, e = [p[k] + ua[k] * t for k in (0, 1)], [p[k] + ub[k] * t for k in (0, 1)]
        bis = [ua[k] + ub[k] for k in (0, 1)]; m = math.hypot(*bis); d = r / math.sin(angle / 2)
        c = [p[k] + bis[k] / m * d for k in (0, 1)]
        a0, a1 = math.atan2(s[1] - c[1], s[0] - c[0]), math.atan2(e[1] - c[1], e[0] - c[0])
        while a1 - a0 > math.pi: a1 -= 2 * math.pi
        while a1 - a0 < -math.pi: a1 += 2 * math.pi
        path += [(c[0] + r * math.cos(a0 + (a1 - a0) * j / n), c[1] + r * math.sin(a0 + (a1 - a0) * j / n)) for j in range(n + 1)]
    return path

def turn(points, quarter):
    for _ in range(quarter): points = [(-y, x) for x, y in points]
    return points
def tilt(points, down=0): return [(C + x, CY + y * TILT + down) for x, y in points]
def svg(points): return "M" + "L".join(f"{x:.1f} {y:.1f}" for x, y in points) + "Z"
def hull(points):
    points = sorted(set(points)); lower, upper = [], []
    for seq, half in ((points, lower), (reversed(points), upper)):
        for p in seq:
            while len(half) > 1 and (half[-1][0] - half[-2][0]) * (p[1] - half[-2][1]) - (half[-1][1] - half[-2][1]) * (p[0] - half[-2][0]) <= 0: half.pop()
            half.append(p)
    return lower[:-1] + upper[:-1]

g = GAP * math.sqrt(2)
arm = rounded([(0, -g), (-HALF + g / 2, -HALF - g / 2), (-HALF + g / 2, -LONG), (HALF - g / 2, -LONG), (HALF - g / 2, -HALF - g / 2)], [0, INNER, OUTER, OUTER, INNER])
arrow = rounded([(0, -LONG + 58), (-46, -LONG + 128), (46, -LONG + 128)], [15, 15, 15])
# Up, right, down, left: light and dark end of the top face, then of the wall.
colors = [("#5BE3EA", "#1597B4", "#0F6F8C", "#084558"), ("#B78BFF", "#7440D8", "#5529A8", "#331670"),
          ("#FFD070", "#EE9A2B", "#BD6C12", "#7A4006"), ("#FF9C86", "#E3543F", "#B1382A", "#6E1D14")]
tops, walls, arrows, defs_t, defs_w = [], [], [], [], []
for i, (a, b, c, d) in enumerate(colors):
    face = tilt(turn(arm, i))
    ys = [y for _, y in face]
    defs_t.append(f'<linearGradient id="t{i}" gradientUnits="userSpaceOnUse" x1="{C}" y1="{min(ys):.0f}" x2="{C}" y2="{max(ys):.0f}"><stop offset="0" stop-color="{a}"/><stop offset="1" stop-color="{b}"/></linearGradient>')
    defs_w.append(f'<linearGradient id="w{i}" gradientUnits="userSpaceOnUse" x1="{C}" y1="{max(ys) - 20:.0f}" x2="{C}" y2="{max(ys) + H:.0f}"><stop offset="0" stop-color="{c}"/><stop offset="1" stop-color="{d}"/></linearGradient>')
    tops.append(f'<path fill="url(#t{i})" d="{svg(face)}"/>')
    walls.append(f'<path fill="url(#w{i})" d="{svg(hull(face + [(x, y + H) for x, y in face]))}"/>')
    arrows.append(f'<path fill="#FFFFFF" d="{svg(tilt(turn(arrow, i)))}"/>')
def ellipse(r, lift, fill): return f'<ellipse cx="{C}" cy="{CY - lift:.1f}" rx="{r}" ry="{r * TILT:.1f}" fill="{fill}"/>'
def save(name, defs, body):
    with open(os.path.join(out, "Assets", name), "w") as f:
        f.write(f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><defs>{"".join(defs)}</defs>{"".join(body)}</svg>\n')
save("1 Walls.svg", defs_w, [walls[0], walls[1], walls[3], walls[2]])
save("2 Pieces.svg", defs_t, tops)
save("3 Arrows.svg", [], arrows)
save("4 Ring.svg", [f'<linearGradient id="r" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FFFFFF"/><stop offset="0.5" stop-color="#B9BDC8"/><stop offset="1" stop-color="#6C7180"/></linearGradient>'],
     [ellipse(124, 0, "url(#r)")])
save("5 Pearl.svg", ['<radialGradient id="p" cx="0.36" cy="0.28" r="0.85"><stop offset="0" stop-color="#FFFFFF"/><stop offset="0.45" stop-color="#F3EEF6"/><stop offset="0.8" stop-color="#C9BFDA"/><stop offset="1" stop-color="#8F86AE"/></radialGradient>'],
     [f'<circle cx="{C}" cy="{CY - 18:.1f}" r="97" fill="url(#p)"/>'])
# Tinted icons keep only brightness, which would make the violet piece vanish. There every piece is light, and the walls stay darker.
LIGHT = {"fill-specializations": [{"appearance": "tinted", "value": "system-light"}]}
def layer(name, glass, **more): return {"image-name": name + ".svg", "name": name[2:], "glass": glass, **more}
def group(name, layers, **more): return {"name": name, "layers": layers, "shadow": {"kind": "layer-color", "opacity": 0.3}, "translucency": {"enabled": False, "value": 0.5}, "specular": True, **more}
icon = {
    "fill-specializations": [{"value": {"automatic-gradient": "extended-srgb:0.13300,0.15700,0.23500,1.00000"}},
                             {"appearance": "dark", "value": {"automatic-gradient": "extended-srgb:0.06300,0.07500,0.12000,1.00000"}},
                             {"appearance": "tinted", "value": "system-dark"}],
    # Front to back, as Icon Composer lists them.
    "groups": [group("Button", [layer("5 Pearl", True, **LIGHT), layer("4 Ring", True)]),
               group("Cross", [layer("3 Arrows", False, opacity=0.85), layer("2 Pieces", True, **LIGHT), layer("1 Walls", False)])],
    "supported-platforms": {"squares": "shared"},
}
with open(os.path.join(out, "icon.json"), "w") as f: json.dump(icon, f, indent=2); f.write("\n")
