"""Makes tracks.lua and ui/maps.js from the tracks read out of the game.

    python tools/make_tracks.py <tracks.json> <0x9EDAAB12.cs>

The second is the game's race script, decompiled: it has the starting grids. Gellhorn's five
circuits are numbered from the shortest and raced both ways, on grids made here; every other
track is raced the way the game does, on its grid.
"""
import json, math, pathlib, re, sys

MAIN = "27EB33D7"  # the hash of "main", the route the game races on
CIRCUITS = [("D4E29AAF", "B12824FE"), ("52FC15FD", "B715ECFE"), ("4762AAD2", "C67FFFCA"),
            ("D550C4D3", "32761BB1"), ("98EEE2F0", "53C9FA15")]
# How the game dresses the map for each circuit, from its race script (0x9EDAAB12, func_082539).
LAYOUTS = [0x18E380C6, 0x75BABBD2, 0x45A4F1A7, 0x4AE662F7, 0x790EA8D2]
LAYOUT_KEYS = (0x9F4E7E44, 0x70EE08F6, 0xEEB4FF18)
# The rest: id, name, track, race (whose grid it is), laps, and the map states it asks for.
def mud(v): return [(0xC7331AA1, v), (0x519DB407, v)]
def club(v): return [(0xC186EB6A, v), (0xCD7CA2FC, v)]
def boone(v): return [(0x95BFEB19, v), (0x421DAEEE, v), (0xED2D8D1A, 0x639C4FFC)]
def ambrosia(v): return [(0x73D5ED72, v), (0x27CA10B6, v), (0x7F9B60FF, 0x639C4FFC)]
RACES = [
    ("c6", "Gellhorn 6", "0D785F12", "12C461AD", 3, [(0x9F4E7E44, 0x3066147C), (0x70EE08F6, 0x639C4FFC), (0xEEB4FF18, 0x3066147C)]),
    ("b1", "Boone Speedway 1", "7D5A40B9", "1E90622C", 5, boone(0xF5A50917)),
    ("b2", "Boone Speedway 2", "C03C9436", "1D4B5FA2", 6, boone(0xC633B0F2)),
    ("a1", "Ambrosia Raceway 1", "BC7002EF", "042F3891", 6, ambrosia(0xF5A50917)),
    ("a2", "Ambrosia Raceway 2", "F1DFBB56", "90BB8F51", 8, ambrosia(0x2E81867C)),
    ("m1", "Mud Club 1", "70990889", "63411B5D", 3, mud(0xF751F43C)),
    ("m2", "Mud Club 2", "A47D5795", "70FB36D1", 4, mud(0x191E8C0B)),
    ("m3", "Mud Club 3", "E7F02E0D", "F9A64E09", 3, club(0x193BBB5C)),
    ("m4", "Mud Club 4", "D0CFF207", "7775C99E", 2, club(0x099F1C23)),
    ("m5", "Mud Club 5", "D9985D4F", "CD4E9D9C", 2, club(0x5F8147EA)),
    ("m6", "Mud Club 6", "9212A5F3", "16608775", 2, club(0x98193919)),
    ("m7", "Mud Club 7", "2BB7A7DC", "2933AD1B", 1, club(0xA58E5403)),
    ("m8", "Mud Club 8", "F67D1B75", "ED3BB534", 1, club(0x6CC4E271)),
    ("o1", "Off-road 1", "CE063221", "40269E2D", 1, []),
    ("o2", "Off-road 2", "49BE8F39", "F1D3963F", 1, []),
    ("o3", "Off-road 3", "A2C19DEF", "5F0711B2", 1, []),
    ("o4", "Off-road 4", "79B504E9", "5425FBEC", 1, []),
    ("o5", "Off-road 5", "C0BC0D25", "87F8C287", 1, []),
    ("o6", "Off-road 6", "EF4FC334", "43F75D30", 1, [(0xFB531422, 0x74B48DD3)]),
    ("o7", "Off-road 7", "AC6D56E4", "4D136C41", 2, [(0x3CF6FEB3, 0xD671DEC9)]),
    ("o8", "Off-road 8", "0D2012B5", "29FFA7A0", 1, []),
    ("s1", "Street 1", "EA9DA4B2", "A1B63459", 1, []),
    ("s2", "Street 2", "58FBCDDC", "D98ECEC6", 1, []),
    ("s3", "Street 3", "59975FF5", "2C20F3E9", 1, []),
    ("s4", "Street 4", "C07E34F8", "84E42572", 1, []),
    ("s5", "Street 5", "1039B691", "FAF1118A", 1, []),
    ("s6", "Street 6", "85D996F9", "CDF1B78C", 1, []),
    ("s7", "Street 7", "467C5081", "000F1BCE", 1, []),
    ("s8", "Street 8", "82769EB8", "F735325D", 2, []),
    ("s9", "Street 9", "1ACCB0D5", "DA4F7892", 1, []),
]
GRID, FRONT, GAP = 16, 6.0, 7.0   # places, metres from the line to the first car, and between cars
MARGIN, LEAST = 4.0, 9.0          # metres a gate counts beyond the track's edges, and its smallest radius
LINE_STEP, LEAST_POINTS = 20, 60   # metres between the points of the racing line the client checks against, closer on a short track
ZONES = 4                          # parts a lap is timed in; each ends at a gate

data = json.load(open(sys.argv[1]))
script = open(sys.argv[2], encoding="utf8", errors="replace").read()
here = pathlib.Path(__file__).resolve().parent.parent


def main_route(key):
    return next(r for r in data[key]["routes"].values() if r["hash"] == MAIN)


def body(start):
    at = script.index(start)
    return script[at:script.index("\n}", at)]


def native_grid(race):
    """The game's own places for a race: where each is, and its heading."""
    name = re.search(rf"case 0x{race}:\s*(?:case 0x\w+:\s*)*return (func_\w+)\(p1\)", body("Cells6 func_119F5A("))[1]
    number = r"(-?[\d.]+(?:E[-+]?\d+)?)f"
    vectors = [tuple(map(float, v)) for v in re.findall(rf"new Vector3\({number}, {number}, {number}\)", body(f"Cells6 {name}("))]
    places = [(p, turn[2]) for p, turn in zip(vectors[::2], vectors[1::2])]
    assert len(vectors) % 2 == 0 and all(math.hypot(*p[:2]) > 100 and abs(h) < 7 for p, h in places), race
    return places


def made_grid(points):
    places = []
    for g in range(GRID):
        pos, (dx, dy), near = behind(points, FRONT + g * GAP)
        side = min(3.0, math.dist(near[2], near[3]) / 4) * (1 if g % 2 else -1)
        places.append(((pos[0] - dy * side, pos[1] + dx * side, pos[2]), math.atan2(-dx, dy)))
    return places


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


def zones(gates, n, oneway):
    """The gates each zone ends at, counted from 1: the nearest to each quarter of the lap. The last is the finish.

    gates are their places on a line of n points. Also how far along the line from the start, in points, each zone starts and ends.
    """
    off = gates if oneway else [(g - gates[-1]) % n for g in gates[:-1]] + [n]
    n = off[-1]
    assert off == sorted(off), (gates, off, n)
    ends = []
    for z in range(1, ZONES):
        first, last = (ends[-1] + 1 if ends else 0), len(gates) - 1 - (ZONES - z)
        ends.append(min(range(first, last + 1), key=lambda i: abs(off[i] - n * z / ZONES)))
    ends.append(len(gates) - 1)
    return [e + 1 for e in ends], [0] + [off[e] for e in ends]


def badges(line, start, cuts, oneway):
    """Where on the menu's map each zone's name goes: near its middle, clear of the rest of the track."""
    xs, ys = [p[0] for p in line], [p[1] for p in line]
    k = min(456 / (max(xs) - min(xs)), 296 / (max(ys) - min(ys)))      # to the size the menu draws it
    pts = [(p[0] * k, p[1] * k) for p in line]
    n, spots = len(pts), []
    apart = max(7, n // 12)
    def between(i, j): return abs(i - j) if oneway else min((i - j) % n, (j - i) % n)
    for a, b in zip(cuts, cuts[1:]):
        def clear(q):
            j = (start + q) % n
            others = [math.dist(pts[j], pts[i]) for i in range(n) if between(i, j) > apart]
            others += [math.dist(pts[j], pts[(start + c) % n]) for c in cuts]
            return min(min(others), 46) - abs(q - (a + b) / 2) / (b - a) * 24
        spots.append(max(range(int(a + (b - a) * .2), int(a + (b - a) * .72) + 1), key=clear))
    return spots


out, maps = [], {}


def add(ident, name, key, laps, states, grid):
    r, oneway = main_route(key), not data[key]["loop"]
    pts = r["p"]
    if oneway:      # from the back of the grid to the finish
        back = min(min(range(len(pts) // 2), key=lambda i: math.dist(pts[i][1], p)) for p, _ in grid)
        length, first, last = pts[r["c"][-1][2]][0] - pts[back][0], back, r["c"][-1][2]
    else:
        length, first, last = pts[-1][0] + math.dist(pts[-1][1], pts[0][1]), 0, len(pts) - 1
    step = min(LINE_STEP, length / LEAST_POINTS)
    # Every gate is a point of the line, or it would cut the corner past one in a hairpin.
    spots, line, kept, near = {c[2] for c in r["c"]}, [], [], None
    for i, p in enumerate(pts[first:last + 1], first):
        if near is None or math.dist(near[:2], p[1][:2]) >= step or i in spots:
            near = p[1]
            line.append(near)
            kept.append(i)
    cps, gates = [], []
    for c in r["c"]:
        assert c[1] == MAIN
        _, mid, a, b = pts[c[2]]
        radius = max(LEAST, math.dist(mid, a) + MARGIN, math.dist(mid, b) + MARGIN)
        at = kept.index(c[2])
        gates.append(at)
        cps.append("{ x = %.2f, y = %.2f, z = %.2f, r = %.1f, at = %d, a = { %.2f, %.2f, %.2f }, b = { %.2f, %.2f, %.2f } }"
                   % (*mid, radius, at + 1, *a, *b))
    places = ["{ x = %.2f, y = %.2f, z = %.2f, h = %.3f }" % (*p, h) for p, h in grid]
    ends, cuts = zones(gates, len(line), oneway)
    out.append(f"    {{\n        id = \"{ident}\", name = \"{name}\", length = {length:.0f}, laps = {laps},{' oneway = true,' if oneway else ''}\n"
               "        states = { " + ", ".join(f"{{ 0x{k:08X}, 0x{v:08X} }}" for k, v in states) + " },\n"
               "        zones = { " + ", ".join(map(str, ends)) + " },\n        checkpoints = {\n" + "".join(f"            {c},\n" for c in cps)
               + "        },\n        grid = {\n" + "".join(f"            {g},\n" for g in places) + "        },\n        line = { "
               + ", ".join(f"{p[0]:.0f}, {p[1]:.0f}" for p in line) + " },\n    },\n")
    start = 0 if oneway else gates[-1]
    along = [pts[kept[(start + c) % len(line)]][0] for c in cuts]
    lengths = [(b - a) % length for a, b in zip(along, along[1:])]
    assert abs(sum(lengths) - length) < 1, ident
    maps[ident] = {"line": [[round(p[0]), round(p[1])] for p in line], "start": start, "cuts": cuts,
                   "names": badges(line, start, cuts, oneway), "metres": [round(m) for m in lengths]}
    if oneway:
        maps[ident]["oneway"] = 1


for n, pair in enumerate(CIRCUITS, 1):
    for way, key in enumerate(pair):
        length = main_route(key)["p"][-1][0]
        add(f"c{n}{'r' if way else ''}", f"Gellhorn {n}" + (" reverse" if way else ""), key,
            3 if length < 2500 else 2 if length < 8000 else 1,
            list(zip(LAYOUT_KEYS, (LAYOUTS[n - 1], 0x639C4FFC, LAYOUTS[n - 1]))), made_grid(main_route(key)["p"]))
for ident, name, key, race, laps, states in RACES:
    add(ident, name, key, laps, states, native_grid(race))

(here / "tracks.lua").write_text(
    "-- The game's own race tracks. Made by tools/make_tracks.py: don't edit.\n"
    "-- A checkpoint is a point on the racing line, how far from it counts, and the track's two edges there;\n"
    "-- at is the nearest point of line, the racing line as x, y, x, y...\n"
    "-- zones: the lap is timed in four parts, and these are the checkpoints they end at.\n"
    "-- h is a heading in radians. states are the map states, key and value, that put the track's own barriers out.\n"
    "-- oneway: from A to B, so no laps; its line runs from the grid to the finish.\nTRACKS = {\n" + "".join(out) + "}\n", encoding="utf8", newline="\n")
(here / "ui" / "maps.js").write_text(
    "// Each track's racing line, a point every 20 m or closer, and its four zones. Made by tools/make_tracks.py: don't edit.\n"
    "// start is the start line's place on line; cuts are where the zones begin and end, counted from there,\n"
    "// names is where on the map each zone's name goes, counted the same way, and metres is how long each is.\n// oneway ones run from A to B: the line starts at the grid and ends at the finish.\nconst MAPS = "
    + json.dumps(maps, separators=(",", ":")) + "\n", encoding="utf8", newline="\n")
