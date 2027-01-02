// The race display and menu. Lua sends what happens (client.lua); the clock
// runs here between its updates. Names come from players: text, never markup.
const $ = id => document.getElementById(id)
const NOTICE = 2600       // ms a notice stays up
const CARD = 12000        // ms the finish card stays up
const SHOWN = 8           // racers in the list during a race
const ACCENT = "#ffb15c", DARK = "#1a0b1f"
const now = () => performance.now()

let start = null          // when the race starts, on this page's clock
let race = null           // what "start" said, and my times
let hubLine = null, lobbyEnds = null, endsAt = null, cardEnds = 0, resultsEnd = null
let warned = false        // off the course: news waits
let metric = true
const notices = []        // { tag, parts, look, until }

const fmt = ms => {
    ms = Math.max(0, Math.round(ms))
    return `${Math.floor(ms / 60000)}:${((ms % 60000) / 1000).toFixed(3).padStart(6, "0")}`
}
const secs = (ms, digits) => (Math.max(0, ms) / 1000).toFixed(digits)
const left = until => {
    const s = Math.max(0, Math.ceil((until - now()) / 1000))
    return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`
}
const gap = (ms, digits = 2) => `${ms < 0 ? "−" : "+"}${(Math.abs(ms) / 1000).toFixed(digits)}`
const ending = n => n % 100 > 10 && n % 100 < 14 ? "th" : ["th", "st", "nd", "rd"][n % 10] || "th"
const plural = n => `${n} ${n === 1 ? "lap" : "laps"}`
const far = metres => metric ? `${(metres / 1000).toFixed(1)} km` : `${(metres / 1609.344).toFixed(1)} mi`
const near = metres => metric ? `${metres} m` : `${Math.round(metres * 3.28084)} ft`
const unit = () => metric ? "km/h" : "mph"
const speed = ms => Math.round(ms * (metric ? 3.6 : 2.23694))      // from metres a second
// The laps of a race on a track, or that it goes from A to B.
const oneway = id => !!(MAPS[id] && MAPS[id].oneway)
const course = (id, laps) => oneway(id) ? "One way" : plural(laps)
const what = (id, laps, metres) => course(id, laps) + (metres ? `, ${far(metres * laps)}` : "")
// Set only when it changes: some of these are asked for every frame.
const put = (id, text) => { const e = $(id); if (e.textContent !== String(text)) e.textContent = text }

function el(tag, text, cls) {
    const e = document.createElement(tag)
    if (text !== undefined) e.textContent = text
    if (cls) e.className = cls
    return e
}

function row(n, name, right, cls) {
    const li = el("li", undefined, cls)
    li.append(el("b", n), el("span", name), el("span", right))
    return li
}

function pill(e, tag, parts, look) {
    e.className = `pill ${look || ""}`
    e.replaceChildren(el("b", tag), ...parts.map(p => el("span", p[0], p[1])))
}

// Tracks --------------------------------------------------------------------------

const SVG = "http://www.w3.org/2000/svg"
function shape(tag, attrs) {
    const e = document.createElementNS(SVG, tag)
    for (const k in attrs) e.setAttribute(k, attrs[k])
    return e
}

const circuit = id => id.replace(/r$/, "")

// Where a place on the ground goes in a picture of the track. North is up, and
// both ways round a circuit are drawn the same.
function placer(id, w, h, pad) {
    const all = [...MAPS[circuit(id)].line, ...(MAPS[circuit(id) + "r"] || MAPS[id]).line]
    const xs = all.map(p => p[0]), ys = all.map(p => p[1])
    const x0 = Math.min(...xs), x1 = Math.max(...xs), y0 = Math.min(...ys), y1 = Math.max(...ys)
    const k = Math.min((w - 2 * pad) / (x1 - x0), (h - 2 * pad) / (y1 - y0))
    const ox = (w - k * (x1 - x0)) / 2, oy = (h - k * (y1 - y0)) / 2
    return (x, y) => [ox + (x - x0) * k, oy + (y1 - y) * k]
}

const path = points => "M" + points.map(p => p.map(v => v.toFixed(1)).join(" ")).join("L")

// A track as points in a picture, counted from its start line.
function drawable(id, w, h, pad) {
    const m = MAPS[id]
    if (!m) return null
    const at = placer(id, w, h, pad), n = m.line.length
    const points = m.line.map((_, i) => at(...m.line[(m.start + i) % n]))
    const point = i => points[m.oneway ? Math.min(n - 1, Math.max(0, i)) : ((i % n) + n) % n]
    const heading = i => {
        const a = point(i - 1), b = point(i + 1), d = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1
        return [(b[0] - a[0]) / d, (b[1] - a[1]) / d]
    }
    return {
        ...m, at, point, heading,
        whole: path(points) + (m.oneway ? "" : "Z"),
        zone: z => path(Array.from({ length: m.cuts[z + 1] - m.cuts[z] + 1 }, (_, i) => point(m.cuts[z] + i))),
        across: (i, size) => {
            const [x, y] = point(i), [u, v] = heading(i)
            return `M${(x + v * size).toFixed(1)} ${(y - u * size).toFixed(1)}L${(x - v * size).toFixed(1)} ${(y + u * size).toFixed(1)}`
        },
    }
}

function outline(svg, id, w, h, pad, width) {
    svg.setAttribute("viewBox", `0 0 ${w} ${h}`)
    const t = drawable(id, w, h, pad)
    svg.replaceChildren(...(t ? [shape("path", { d: t.whole, stroke: "currentColor", "stroke-width": width })] : []))
}

// Menu ------------------------------------------------------------------------------

let tracks = [], picked = null, laps = 1, maxLaps = 1
const kept = {}           // best times already heard, so they don't blink

const other = back => tracks.find(t => t.id === circuit(picked.id) + (back ? "r" : ""))
const isBack = () => picked.id.endsWith("r")

function drawMap() {
    const t = drawable(picked.id, 540, 380, 42), svg = $("map")
    svg.replaceChildren()
    if (!t) return
    svg.append(shape("path", { d: t.whole, stroke: "#ffffff", "stroke-width": 6 }))
    const ticks = t.cuts.slice(1, -1).map(c => t.across(c, 11)).join("")
    const ends = t.across(0, 15) + (t.oneway ? t.across(t.cuts[t.cuts.length - 1], 15) : "")
    for (const [d, stroke, width] of [[ticks, DARK, 8], [ticks, ACCENT, 3.5], [ends, DARK, 14], [ends, "#ffffff", 7]])
        svg.append(shape("path", { d, stroke, "stroke-width": width }))
    t.names.forEach((_, z) => {
        const i = Math.floor(t.cuts[z] + (t.cuts[z + 1] - t.cuts[z]) * .79), [x, y] = t.point(i), [u, v] = t.heading(i)
        const arrow = shape("path", { d: "M-10 -11L14 0L-10 11L-5 0Z", stroke: DARK, "stroke-width": 4, "paint-order": "stroke",
            transform: `translate(${x} ${y}) rotate(${Math.atan2(v, u) * 180 / Math.PI})` })
        arrow.style.fill = ACCENT
        svg.append(arrow)
    })
    t.names.forEach((i, z) => {
        const [x, y] = t.point(i), name = shape("text", { x, y: y + 6 })
        name.textContent = `Z${z + 1}`
        svg.append(shape("rect", { x: x - 16, y: y - 12, width: 32, height: 24, fill: "#150b1e", stroke: "#ffffff", "stroke-width": 1.5 }), name)
    })
}

function drawBest() {
    const rows = kept[picked.id + laps]
    if (!rows) return $("best").replaceChildren()
    $("best").replaceChildren(...(rows.length
        ? rows.slice(0, 8).map((b, i) => row(i + 1, b.name, fmt(b.ms), b.me ? "me" : ""))
        : [row("", "No times yet", "")]))
}

function show() {
    for (const b of $("circuits").children) b.setAttribute("aria-pressed", b.dataset.id === circuit(picked.id))
    drawMap()
    put("laps", laps)
    $("less").disabled = laps <= 1
    $("more").disabled = laps >= maxLaps
    $("forward").setAttribute("aria-pressed", !isBack())
    $("reverse").setAttribute("aria-pressed", isBack())
    $("direction").hidden = !other(false) || !other(true)
    $("lapping").hidden = oneway(picked.id)
    put("best-what", `${isBack() ? "Reverse, " : other(true) ? "Forward, " : ""}${course(picked.id, laps)}`)
    put("sum", `${picked.name}, ${what(picked.id, laps, picked.length).toLowerCase()}`)
    drawBest()
    ugc.send({ type: "best", track: picked.id, laps })
}

function pick(t, n) {
    if (!t) return
    picked = t
    laps = oneway(t.id) ? 1 : Math.min(maxLaps, Math.max(1, n))
    show()
}

function menu(m) {
    $("menu").hidden = !m.open
    if (!m.open) return
    tracks = m.tracks
    maxLaps = m.maxLaps
    $("circuits").replaceChildren(...tracks.filter(t => t.id === circuit(t.id) || !tracks.some(o => o.id === circuit(t.id))).map(t => {
        const b = el("button"), svg = shape("svg", {}), name = el("span", t.name)
        b.dataset.id = circuit(t.id)
        outline(svg, t.id, 74, 50, 5, 3)
        name.append(el("small", `${far(t.length)}, ${t.checkpoints} gates`))
        b.append(svg, name)
        b.onclick = () => pick(t, t.laps)
        return b
    }))
    const same = picked && tracks.find(t => t.id === picked.id)
    pick(same || tracks[0], same ? laps : tracks[0].laps)
}

$("forward").onclick = () => pick(other(false), laps)
$("reverse").onclick = () => pick(other(true), laps)
$("less").onclick = () => pick(picked, laps - 1)
$("more").onclick = () => pick(picked, laps + 1)
$("close").onclick = () => ugc.send({ type: "close" })
$("host").onclick = () => ugc.send({ type: "host", track: picked.id, laps })
// Esc closes on the way up: the game gets the keyboard back then, and would take
// one still held down as its own and open its pause menu.
let escaping = false
addEventListener("keydown", e => { if (e.key === "Escape" && !$("menu").hidden) escaping = true })
addEventListener("keyup", e => {
    if (e.key !== "Escape" || !escaping) return
    escaping = false
    if (!$("menu").hidden) ugc.send({ type: "close" })
})

// At the race start -----------------------------------------------------------------

function hub(m) {
    hubLine = !m.kind ? null : {
        text: m.kind === "free" ? "Free to race"
            : m.kind === "foot" ? "Bring a vehicle"
            : m.kind === "on" ? oneway(m.id) ? `${m.track}, a race is on` : `${m.track}, lap ${m.lap} of ${m.laps}`
            : `${m.track}, ${course(m.id, m.laps).toLowerCase()}${m.full ? ", full" : m.away ? ", from the marked start" : ""}`,
        ends: m.kind === "open" ? now() + m.closesIn : null,
    }
}

function tower(leftText, rightText, look, rows) {
    $("tower").hidden = false
    $("tower").className = look
    $("about").hidden = look !== "wide"
    put("tower-left", leftText)
    put("tower-right", rightText)
    $("racers").replaceChildren(...rows)
}

function lobby(m) {
    lobbyEnds = m.open ? now() + m.closesIn : null
    if (!m.open) {
        if (!race) $("tower").hidden = true
        return
    }
    tower(m.track, left(lobbyEnds), "wide", m.racers.map((r, i) => row(i + 1, r.name, r.host ? "Host" : "", r.me ? "me" : "")))
    put("about-what", what(m.id, m.laps, m.length))
    put("about-count", `${m.racers.length} of ${m.places} racers`)
    outline($("about-map"), m.id, 120, 84, 9, 4)
}

// The race ----------------------------------------------------------------------------

// The rows a list has room for: all of them, or the front three and those around me.
function around(count, me) {
    const all = Array.from({ length: count }, (_, i) => i)
    if (count <= SHOWN) return all
    const rest = SHOWN - 3, first = Math.max(3, Math.min(count - rest, me - Math.floor(rest / 2)))
    return [...all.slice(0, 3), ...all.slice(first, first + rest)]
}

function list(indexes, make) {
    const rows = []
    indexes.forEach((i, k) => {
        if (k && i !== indexes[k - 1] + 1) rows.push(el("li", undefined, "skip"))
        rows.push(make(i))
    })
    return rows
}

let live = null           // the map in the corner: the track, its zones' lines and the racers' dots

function drawLive(id) {
    const svg = $("live"), t = drawable(id, 180, 140, 9)
    svg.replaceChildren()
    live = t && { at: t.at, zones: [], dots: new Map() }
    if (!t) return
    svg.append(shape("path", { d: t.whole, stroke: "rgba(15,6,20,.8)", "stroke-width": 9 }))
    for (let z = 0; z < t.cuts.length - 1; z++) {
        live.zones[z] = shape("path", { d: t.zone(z), "stroke-width": 4.5 })
        svg.append(live.zones[z])
    }
    const ticks = (t.oneway ? t.cuts : t.cuts.slice(0, -1)).map(c => t.across(c, 6)).join("")
    svg.append(shape("path", { d: ticks, stroke: DARK, "stroke-width": 5 }), shape("path", { d: ticks, stroke: "#ffffff", "stroke-width": 2 }))
}

function cell(z) {
    const e = el("div"), top = el("p")
    e.gap = el("span", "", "d")
    e.time = el("b", "–", "t")
    e.pace = el("span", "")
    top.append(el("b", `Z${z + 1}`), e.gap)
    e.append(top, e.time, e.pace)
    e.className = "cell"
    return e
}
const pace = (z, ms) => MAPS[race.id] && ms > 0 ? `${speed(MAPS[race.id].metres[z] / ms * 1000)} ${unit()}` : ""
const look = c => c.first ? "first" : c.gap != null && c.gap < 0 ? "good" : "flat"
const COLOURS = { first: "#c9a2ff", good: "#7ff0b0", flat: "#d9d1df" }

function fill(e, z, c, extra = "") {
    e.className = `cell ${c ? look(c) : ""} ${extra}`
    e.gap.textContent = c && c.gap != null ? gap(c.gap) : ""
    e.time.textContent = c ? secs(c.ms, 2) : "–"
    e.pace.textContent = c ? pace(z, c.ms) : ""
}

// The zones: the one I am in, those done this lap, and last lap's until then.
function drawZones() {
    race.zones.forEach((_, z) => {
        const c = race.cells[z], here = z === race.zone && !race.finished
        const old = c && c.lap < race.lap && !(race.zone === 0 && z === race.zones.length - 1)
        fill($("cells").children[z], z, here ? null : c, here ? "now" : old ? "old" : "")
        if (live) live.zones[z].setAttribute("stroke", here ? ACCENT : c && !old ? COLOURS[look(c)] : "rgba(255,255,255,.65)")
    })
}

function begin(m) {
    results({ open: false })
    lobbyEnds = null
    race = { ...m, per: m.total / m.laps, times: [], best: null, finished: false, cells: [], zone: 0, zoneFrom: 0, metres: 0, lap: 1, passed: 0, seen: null }
    start = now() + m.startIn
    endsAt = null
    notices.length = 0
    $("done").hidden = true
    tower(m.track, course(m.id, m.laps), "", list(around(m.racers.length, m.slot - 1), i => row(i + 1, m.racers[i], "", i === m.slot - 1 ? "me" : "")))
    $("cells").replaceChildren(...m.zones.map((_, z) => cell(z)))
    drawLive(m.id)
    drawZones()
    put("speed-unit", unit())
    put("speed-n", 0)
}

// soft gives way to anything else.
function notice(tag, parts, look, soft) {
    if (soft && notices.length) return
    if (notices.length < 4) notices.push({ tag, parts, look, until: null })
}

// My own laps and which zone I am in, at once. The server's times for a zone
// follow in "zone".
function checkpoint(m) {
    if (!race) return
    const { per, times } = race
    times[m.passed] = m.at
    const k = (m.passed - 1) % per + 1, done = m.passed === m.total
    const z = race.zones.indexOf(k)
    if (z >= 0) {
        race.cells[z] = { ms: m.at - race.zoneFrom, lap: race.lap, gap: null }
        race.zone = (z + 1) % race.zones.length
        race.zoneFrom = m.at
        race.metres = 0
    }
    race.lap = m.lap
    race.passed = m.passed
    if (k === per) {
        const n = m.passed / per, t = m.at - (times[m.passed - per] || 0), d = race.best && t - race.best
        if (!done) {
            notice(d < 0 ? `Lap ${n}, your best` : `Lap ${n}`, [[fmt(t)], ...(d === null ? [] : [[gap(d), "d"]])], d < 0 ? "good" : "flat")
            if (n === race.laps - 1) notice("Last lap", [])
        }
        if (d === null || d < 0) race.best = t
    }
    if (done) race.finished = m.at
    drawZones()
}

function zone(m) {
    if (!race) return
    const c = { ms: m.ms, gap: m.gap, first: m.first, lap: m.lap }
    race.cells[m.zone - 1] = c
    drawZones()
    if (race.finished) return
    notice(`Zone ${m.zone}${m.first ? ", race best" : ""}`,
        [[secs(m.ms, 3)], ...(m.gap != null ? [[gap(m.gap), "d"]] : []), [pace(m.zone - 1, m.ms)]], look(c), true)
}

function standings(m) {
    if (!race) return
    // Small steps would make the clock jump; the race's own times don't use it.
    const s = now() - m.elapsed
    if (start === null || Math.abs(s - start) > 80) start = s
    endsAt = m.endsIn === undefined || m.endsIn === null ? null : now() + m.endsIn
    const mine = m.rows.findIndex(r => r.id === m.me)
    const rows = list(around(m.rows.length, mine), i => {
        const r = m.rows[i]
        return row(r.place, r.name, r.finished != null ? fmt(r.finished) : r.out ? "Out" : r.gap != null ? gap(r.gap) : "",
            r.id === m.me ? "me" : r.out ? "out" : "")
    })
    $("tower").className = m.rows.some(r => r.finished != null) ? "times" : ""
    $("racers").replaceChildren(...rows)
    if (!live) return
    const seen = new Set()
    for (const r of [...m.rows].sort((a, b) => (a.id === m.me) - (b.id === m.me))) {
        if (r.out || r.x == null) continue
        seen.add(r.id)
        let g = live.dots.get(r.id)
        if (!g) {
            const me = r.id === m.me
            g = shape("g", {})
            if (me) g.append(shape("circle", { r: 10.5, fill: DARK }))
            g.append(shape("circle", { r: me ? 8 : 4.5, fill: me ? ACCENT : "#ffffff", stroke: me ? "#ffffff" : DARK, "stroke-width": me ? 2.5 : 2 }))
            g.style.transition = "transform .5s linear"
            live.dots.set(r.id, g)
            $("live").append(g)
        }
        const [x, y] = live.at(r.x, r.y)
        g.style.transform = `translate(${x.toFixed(1)}px, ${y.toFixed(1)}px)`
    }
    for (const [id, g] of live.dots) if (!seen.has(id)) { g.remove(); live.dots.delete(id) }
}

function finished(f) {
    if (!f.me) return notice(f.place + ending(f.place), [[f.name], [fmt(f.ms)]], "plain")
    if (!race) return
    notices.length = 0
    race.finished = f.ms
    drawZones()
    put("done-what", `${race.track}, ${course(race.id, race.laps)}`)
    put("done-place", f.place)
    put("done-th", ending(f.place))
    put("done-time", fmt(f.ms))
    put("done-behind", f.behind ? `${gap(f.behind.ms, 3)} behind ${f.behind.name}` : "Winner")
    put("done-lap", f.best && !oneway(race.id) ? `Best lap ${fmt(f.best)}` : "")
    put("done-how", f.how === "record" ? "New track record" : f.how === "best" ? "Your best time yet" : "")
    $("done-cells").replaceChildren(...f.zones.map((c, z) => {
        const e = cell(z)
        fill(e, z, c)
        return e
    }))
    cardEnds = now() + CARD
    $("done").hidden = false
}

// The arrow: a thick one lying on a tilted plane, turned to the next gate.
let turned = null
function arrow(turn) {
    if (turned !== null && Math.abs(turn - turned) < .005) return
    turned = turn
    const c = Math.cos(turn), s = Math.sin(turn), SIZE = 44, TILT = .74, THICK = 9
    const top = [[0, 1.35], [.68, -.85], [0, -.38], [-.68, -.85]].map(([x, y]) => {
        const u = x * c + y * s, v = y * c - x * s, k = SIZE / (1 + .2 * v)
        return [u * k, -v * k * TILT]
    })
    const low = top.map(([x, y]) => [x, y + THICK])
    // All wound the same way, or two that overlap would cut a hole.
    const poly = p => {
        const area = p.reduce((a, [x, y], i) => a + x * p[(i + 1) % p.length][1] - y * p[(i + 1) % p.length][0], 0)
        return path(area < 0 ? [...p].reverse() : p) + "Z"
    }
    const sides = top.map((p, i) => poly([p, top[(i + 1) % 4], low[(i + 1) % 4], low[i]])).join("") + poly([low[0], low[1], low[2]]) + poly([low[0], low[2], low[3]])
    const right = poly([top[0], top[1], top[2]]), other = poly([top[0], top[2], top[3]])
    $("arrow-edge").setAttribute("d", sides + right + other)
    $("arrow-side").setAttribute("d", sides)
    $("arrow-right").setAttribute("d", right)
    $("arrow-left").setAttribute("d", other)
}

// The gates, over the game: a and b are each post's foot and top, as parts of
// the screen. Slim posts with a flag, chequered on the last.
const drawn = []
const set = (e, attrs) => { for (const k in attrs) e.setAttribute(k, attrs[k]) }
function gatePart(i, a, b, isLast, cls) {
    let g = drawn[i]
    if (!g) {
        g = drawn[i] = { g: shape("g", { class: cls }), ground: shape("path", {}), posts: [] }
        g.g.append(g.ground)
        for (let k = 0; k < 2; k++) {
            const p = { all: shape("g", {}), edge: shape("path", { stroke: DARK, "stroke-opacity": .45 }), post: shape("path", {}), flag: shape("path", {}), marks: shape("path", {}) }
            p.marks.style.fill = DARK
            p.all.append(p.edge, p.post, p.flag, p.marks)
            g.g.append(p.all)
            g.posts.push(p)
        }
        $("gates").append(g.g)
    }
    const W = innerWidth, H = innerHeight, colour = isLast ? "#ffffff" : ACCENT, least = H / 540
    g.g.style.display = a || b ? "" : "none"
    g.ground.style.display = a && b ? "" : "none"
    if (a && b) set(g.ground, { d: path([[a[0] * W, a[1] * H], [b[0] * W, b[1] * H]]), stroke: colour, "stroke-width": least, "stroke-opacity": .55 })
    ;[a, b].forEach((p, k) => {
        const e = g.posts[k]
        e.all.style.display = p ? "" : "none"
        if (!p) return
        const x1 = p[0] * W, y1 = p[1] * H, x2 = p[2] * W, y2 = p[3] * H
        const w = Math.min(H * .008, Math.max(least, Math.hypot(x2 - x1, y2 - y1) * .028))
        // The flags point at each other.
        const from = [a, b][1 - k], side = (from ? from[2] < p[2] : k) ? -1 : 1
        const d = path([[x1, y1], [x2, y2]])
        set(e.edge, { d, "stroke-width": w + least * 2 })
        set(e.post, { d, stroke: colour, "stroke-width": w })
        const fw = w * (isLast ? 7 : 5) * side, fh = w * (isLast ? 4.6 : 3.6)
        e.flag.style.fill = colour
        e.flag.setAttribute("d", isLast ? path([[x2, y2], [x2 + fw, y2], [x2 + fw, y2 + fh], [x2, y2 + fh]]) + "Z" : path([[x2, y2], [x2 + fw, y2 + fh / 2], [x2, y2 + fh]]) + "Z")
        let m = ""
        if (isLast) for (let i = 0; i < 12; i++) {
            const c = i % 4, r = Math.floor(i / 4)
            if ((c + r) % 2) m += path([[x2 + fw * c / 4, y2 + fh * r / 3], [x2 + fw * (c + 1) / 4, y2 + fh * r / 3], [x2 + fw * (c + 1) / 4, y2 + fh * (r + 1) / 3], [x2 + fw * c / 4, y2 + fh * (r + 1) / 3]]) + "Z"
        }
        e.marks.setAttribute("d", m)
    })
}

function gate(m) {
    $("gates").toggleAttribute("hidden", !m.on)
    $("way").hidden = !m.on
    warned = m.on && m.warn
    if (!m.on) return
    gatePart(0, m.after && m.after.a, m.after && m.after.b, m.afterLast, "after")
    gatePart(1, m.a, m.b, m.last, "")
    $("way").className = m.warn ? "bad" : ""
    put("metres", near(m.metres))
    arrow(m.turn)
    if (!race) return
    // How far I have come in this zone, for my speed through it so far.
    const t = now()
    if (race.seen !== null) race.metres += m.speed * Math.min(500, t - race.seen) / 1000
    race.seen = t
    put("speed-n", speed(m.speed))
}

function results(m) {
    $("results").hidden = !m.open
    resultsEnd = m.open ? now() + m.closesIn : null
    if (!m.open) return
    put("results-what", `${m.track}, ${course(m.id, m.laps)}`)
    $("results").classList.toggle("many", m.results.length > SHOWN)
    // The fastest are marked, when there was anyone to be faster than.
    const least = of => m.results.length > 1 ? Math.min(...m.results.map(r => of(r) || Infinity)) : null
    const lap = least(r => r.best), zones = m.results[0] ? m.results[0].zones.map((_, z) => least(r => r.zones[z])) : []
    $("results-rows").replaceChildren(...m.results.map(r => {
        const tr = el("tr", undefined, r.id === m.me ? "me" : r.out ? "out" : "")
        const none = r.finished == null
        tr.append(el("td", r.place), el("td", r.name), el("td", none ? r.out ? "Out" : "Not finished" : fmt(r.finished)),
            el("td", r.gap != null ? gap(r.gap, 3) : ""), el("td", r.best ? fmt(r.best) : "", r.best === lap ? "fast" : ""),
            ...r.zones.map((ms, z) => el("td", ms ? secs(ms, 2) : "", ms === zones[z] ? "fast" : "")))
        return tr
    }))
    $("results-record").replaceChildren()
    if (m.record) $("results-record").append(`Track record ${fmt(m.record.ms)}, ${m.record.name}`, ...(m.record.new ? [el("b", "New")] : []))
}

function end() {
    race = start = endsAt = null
    notices.length = 0
    for (const id of ["tower", "lights", "corner", "done"]) $(id).hidden = true
    gate({ on: false })
}

// Each frame -----------------------------------------------------------------------------

let shown = null
function news(t) {
    if (warned) return ["bad", warned === "missed" ? "Missed a gate" : "Wrong way", [[warned === "missed" ? "Turn back" : "Turn around"]]]
    let n = notices[0]
    if (n && n.until && t > n.until) {
        notices.shift()
        n = notices[0]
    }
    if (n) {
        n.until = n.until || t + NOTICE
        return [n.look, n.tag, n.parts]
    }
    if (hubLine && !race) return ["", "Race start", [[hubLine.text], ...(hubLine.ends === null ? [] : [[left(hubLine.ends), "till"]])]]
}

function frame() {
    const t = now()
    if (lobbyEnds !== null) put("tower-right", left(lobbyEnds))
    if (resultsEnd !== null) put("results-close", `Closes in ${Math.max(0, Math.ceil((resultsEnd - t) / 1000))}`)
    if (race) {
        const ms = t - start, going = ms >= 0
        $("lights").hidden = ms < -5000 || ms > 1200
        // The lights stand where the arrow goes.
        $("way").style.display = $("lights").hidden ? "" : "none"
        if (!$("lights").hidden) {
            const n = Math.ceil(-ms / 1000)
            $("lights").className = going ? "go" : ""
            put("number", going ? "GO" : n)
            document.querySelectorAll("#lights i").forEach((e, i) => { e.className = i <= 5 - n ? "on" : "" })
        }
        $("corner").hidden = false
        $("speed").hidden = $("cells").hidden = !going || race.finished !== false
        if (going) {
            put("tower-left", oneway(race.id) ? `Gate ${Math.min(race.passed + 1, race.total)}/${race.total}` : `Lap ${race.lap}/${race.laps}`)
            put("tower-right", fmt(race.finished === false ? ms : race.finished))
            if (race.finished === false) {
                const e = $("cells").children[race.zone], took = ms - race.zoneFrom
                e.time.textContent = secs(took, 1)
                e.pace.textContent = took > 500 && race.metres ? `${speed(race.metres / took * 1000)} ${unit()}` : ""
            }
        }
        $("done-card").hidden = t > cardEnds
        $("done-wait").hidden = endsAt === null
        if (endsAt !== null) put("done-left", left(endsAt))
    }
    const line = news(t), key = JSON.stringify(line)
    if (key !== shown) {
        shown = key
        $("news").hidden = !line
        if (line) pill($("news"), line[1], line[2], line[0])
    }
    requestAnimationFrame(frame)
}
requestAnimationFrame(frame)

ugc.onMessage(m => {
    if (m.metric !== undefined) metric = m.metric
    switch (m.type) {
    case "menu": menu(m); break
    case "best":
        kept[m.track + m.laps] = m.rows
        if (picked && m.track === picked.id && m.laps === laps) drawBest()
        break
    case "hub": hub(m); break
    case "lobby": lobby(m); break
    case "start": begin(m); break
    case "checkpoint": checkpoint(m); break
    case "zone": zone(m); break
    case "gate": gate(m); break
    case "standings": standings(m); break
    case "finished": finished(m); break
    case "out": notice("Out", [[`${m.name} ${m.why}`]], "plain"); break
    case "over": results({ ...m, open: true }); end(); break
    case "results": results(m); break
    case "left": end(); break
    }
})
