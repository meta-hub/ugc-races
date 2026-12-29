"""Makes tracks.lua and ui/maps.js from the tracks read out of the game.

    python tools/make_tracks.py <tracks.json>

Circuits are numbered from the shortest; each is raced both ways.
"""
import json, math, pathlib, sys

MAIN = "27EB33D7"  # the hash of "main", the route the game races on
CIRCUITS = [("D4E29AAF", "B12824FE"), ("52FC15FD", "B715ECFE"), ("4762AAD2", "C67FFFCA"),
            ("D550C4D3", "32761BB1"), ("98EEE2F0", "53C9FA15")]
# How the game dresses the map for each circuit, from its race script (0x9EDAAB12, func_082539).
LAYOUTS = [0x18E380C6, 0x75BABBD2, 0x45A4F1A7, 0x4AE662F7, 0x790EA8D2]
GRID, FRONT, GAP = 16, 6.0, 7.0   # places, metres from the line to the first car, and between cars
MARGIN, LEAST = 4.0, 9.0          # metres a gate counts beyond the track's edges, and its smallest radius
LINE_STEP = 20                     # metres between the points of the racing line the client checks against
ZONES = 4                          # parts a lap is timed in; each ends at a gate

data = json.load(open(sys.argv[1]))
here = pathlib.Path(__file__).resolve().parent.parent


def main_route(key):
    return next(r for r in data[key]["routes"].values() if r["hash"] == MAIN)


def behind(points, metres):
    """The place this far back along the loop from its first point, the way it faces and the way across it."""
    ring = [p[1] for p in points]
    at, i = ring[0], len(ring) - 1
    while True:
        step = math.dist(at, ring[i])
        if step >= metres and step > 0.01:
            t = metres / step
            pos = [a + (b - a) * t for a, b in zip(at, ring[i])]
            dx, dy = at[0] - ring[i][0], at[1] - ring[i][1]
            n = math.hypot(dx, dy)
            return pos, (dx / n, dy / n), points[i]
        metres -= step
        at, i = ring[i], i - 1


def zones(gates, n):
    """The gates each zone ends at, counted from 1: the nearest to each quarter of the lap. The last is the start line.

    gates are their places on a line of n points. Also how far round the line, in points, each zone starts and ends.
    """
    off = [(g - gates[-1]) % n for g in gates[:-1]] + [n]
    assert off == sorted(off)
    ends = []
    for z in range(1, ZONES):
        first, last = (ends[-1] + 1 if ends else 0), len(gates) - 1 - (ZONES - z)
        ends.append(min(range(first, last + 1), key=lambda i: abs(off[i] - n * z / ZONES)))
    ends.append(len(gates) - 1)
    return [e + 1 for e in ends], [0] + [off[e] for e in ends]


def badges(line, start, cuts):
    """Where on the menu's map each zone's name goes: near its middle, clear of the rest of the track."""
    xs, ys = [p[0] for p in line], [p[1] for p in line]
    k = min(456 / (max(xs) - min(xs)), 296 / (max(ys) - min(ys)))      # to the size the menu draws it
    pts = [(p[0] * k, p[1] * k) for p in line]
    n, spots = len(pts), []
    for a, b in zip(cuts, cuts[1:]):
        def clear(q):
            j = (start + q) % n
            others = [math.dist(pts[j], pts[i]) for i in range(n) if min((i - j) % n, (j - i) % n) > 7]
            others += [math.dist(pts[j], pts[(start + c) % n]) for c in cuts]
            return min(min(others), 46) - abs(q - (a + b) / 2) / (b - a) * 24
        spots.append(max(range(int(a + (b - a) * .2), int(a + (b - a) * .72) + 1), key=clear))
    return spots


out, maps = [], {}
for n, pair in enumerate(CIRCUITS, 1):
    for way, key in enumerate(pair):
        r = main_route(key)
        pts = r["p"]
        name = f"Circuit {n}" + (" reverse" if way else "")
        ident = f"c{n}{'r' if way else ''}"
        length = pts[-1][0] + math.dist(pts[-1][1], pts[0][1])
        line, near = [], None
        for p in pts:
            if near is None or math.dist(near[:2], p[1][:2]) >= LINE_STEP:
                near = p[1]
                line.append(near)
        cps, gates = [], []
        for c in r["c"]:
            _, mid, a, b = pts[c[2]]
            radius = max(LEAST, math.dist(mid, a) + MARGIN, math.dist(mid, b) + MARGIN)
            at = min(range(len(line)), key=lambda i: math.dist(line[i], mid)) + 1
            gates.append(at - 1)
            cps.append("{ x = %.2f, y = %.2f, z = %.2f, r = %.1f, at = %d, a = { %.2f, %.2f, %.2f }, b = { %.2f, %.2f, %.2f } }"
                       % (*mid, radius, at, *a, *b))
        grid = []
        for g in range(GRID):
            pos, (dx, dy), near = behind(pts, FRONT + g * GAP)
            side = min(3.0, math.dist(near[2], near[3]) / 4) * (1 if g % 2 else -1)
            grid.append("{ x = %.2f, y = %.2f, z = %.2f, h = %.3f }"
                        % (pos[0] - dy * side, pos[1] + dx * side, pos[2], math.atan2(-dx, dy)))
        ends, cuts = zones(gates, len(line))
        lengths = [(b - a) * length / len(line) for a, b in zip(cuts, cuts[1:])]
        laps = 3 if length < 2500 else 2 if length < 8000 else 1
        out.append(f"    {{\n        id = \"{ident}\", name = \"{name}\", length = {length:.0f}, laps = {laps}, layout = 0x{LAYOUTS[n - 1]:08X},\n"
                   "        zones = { " + ", ".join(map(str, ends)) + " },\n        checkpoints = {\n" + "".join(f"            {c},\n" for c in cps)
                   + "        },\n        grid = {\n" + "".join(f"            {g},\n" for g in grid) + "        },\n        line = { "
                   + ", ".join(f"{p[0]:.0f}, {p[1]:.0f}" for p in line) + " },\n    },\n")
        maps[ident] = {"line": [[round(p[0]), round(p[1])] for p in line], "start": gates[-1], "cuts": cuts,
                       "names": badges(line, gates[-1], cuts), "metres": [round(m) for m in lengths]}

(here / "tracks.lua").write_text(
    "-- The game's own race tracks at one hub. Made by tools/make_tracks.py: don't edit.\n"
    "-- A checkpoint is a point on the racing line, how far from it counts, and the track's two edges there;\n"
    "-- at is the nearest point of line, the racing line as x, y, x, y...\n"
    "-- zones: the lap is timed in four parts, and these are the checkpoints they end at.\n"
    "-- h is a heading in radians. layout is the map state that puts the circuit's own barriers out.\nTRACKS = {\n" + "".join(out) + "}\n", encoding="utf8", newline="\n")
(here / "ui" / "maps.js").write_text(
    "// Each track's racing line, a point every 20 m, and its four zones. Made by tools/make_tracks.py: don't edit.\n"
    "// start is the start line's place on line; cuts are where the zones begin and end, counted from there,\n"
    "// names is where on the map each zone's name goes, counted the same way, and metres is how long each is.\nconst MAPS = "
    + json.dumps(maps, separators=(",", ":")) + "\n", encoding="utf8", newline="\n")
