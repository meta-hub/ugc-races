-- Races, the server's half. One race at a time: a player at a race blip sets one
-- up, others there join, and it starts when they say so or the time is up. The
-- server puts the cars on the grid and picks one start moment on its own clock.
-- Clients report each checkpoint with Timer.server(), and the server checks
-- each report against where it last saw the player.

local C = CONFIG

local byId = {}
for _, t in ipairs(TRACKS) do byId[t.id] = t end

local online = {}   -- player -> true
local lobby         -- { track, laps, closes, order = { player, ... }, at = { player -> where } }: the race being set up
local race          -- the race that is on
local back = {}     -- player -> { at, to }: to be put back where they set off from, and when
local nextRace = 1

-- Best times last in Storage on a dedicated server; elsewhere until the resource stops.
local Store = Storage or (function()
    local kept = {}
    return { get = function(k) return kept[k] end, set = function(k, v) kept[k] = v end }
end)()

local function say(player, text)
    Net.toClient(player, "chat:add", { author = "Races", text = text })
end

local function dist(a, b)
    return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2)
end

local function name(player)
    return Players.name(player) or ("player " .. player)
end

local function clock(ms)
    return ("%d:%06.3f"):format(ms // 60000, (ms % 60000) / 1000)
end

local function laps(track, n)
    return track.oneway and "one way" or n == 1 and "1 lap" or n .. " laps"
end

-- Clients know where the race blips are; the server only where a player was
-- when they set a race up or joined it.
local function near(player, at, metres)
    local pos = Players.position(player)
    return pos and at and dist(pos, at) <= metres and pos or nil
end

-- Best times ----------------------------------------------------------------

local function bestKey(track, n) return ("best_%s_%d"):format(track.id, n) end

local function whoIs(player) return Players.identity(player) or name(player) end

local function best(track, n)
    local data = Store.get(bestKey(track, n))
    return data and Json.decode(data) or {}
end

-- One time a player: their best. Returns "record" for the best of all, "best"
-- for better than the time they had.
local function record(track, n, player, ms)
    local who, had = whoIs(player), nil
    local list = best(track, n)
    for i, b in ipairs(list) do
        if b.who == who then
            if b.ms <= ms then return end
            had = true
            table.remove(list, i)
            break
        end
    end
    list[#list + 1] = { who = who, name = name(player), ms = ms }
    table.sort(list, function(a, b) return a.ms < b.ms end)
    while #list > C.bestTimes do table.remove(list) end
    Store.set(bestKey(track, n), Json.encode(list))
    return list[1].who == who and "record" or had and "best" or nil
end

-- Each player's best time through each zone of a track, in any race on it. A
-- zone never driven is false.
local function zoneKey(track, player)
    return ("zones_%s_%s"):format(track.id, (whoIs(player):gsub("[^%w]", "_"):sub(1, 80)))
end

local function savedZones(track, player)
    local data = Store.get(zoneKey(track, player))
    local kept, out = data and Json.decode(data) or {}, {}
    for z in ipairs(track.zones) do out[z] = kept[z] or false end
    return out
end

-- The race being set up -------------------------------------------------------

-- What every client shows: the race being set up, or that one is on.
local function state(now)
    if race then
        return { racing = race.track.name, on = race.track.id, laps = race.laps, lap = race.lap }
    elseif lobby then
        local names = {}
        for i, p in ipairs(lobby.order) do names[i] = name(p) end
        return {
            track = lobby.track.name, id = lobby.track.id, places = #lobby.track.grid, laps = lobby.laps, closesIn = math.max(0, lobby.closes - now),
            racers = names, ids = lobby.order, host = lobby.order[1],
            full = #lobby.order >= #lobby.track.grid,
        }
    end
    return {}
end

local function tellState()
    local s = state(Timer.now())
    for player in pairs(online) do
        s.you = player
        Net.toClient(player, "races:state", s)
    end
end

local function leaveLobby(player)
    if not lobby then return false end
    for i, p in ipairs(lobby.order) do
        if p == player then
            table.remove(lobby.order, i)
            if #lobby.order == 0 then lobby = nil end
            tellState()
            return true
        end
    end
    return false
end

local function inLobby(player)
    for _, p in ipairs(lobby and lobby.order or {}) do
        if p == player then return true end
    end
    return false
end

local function start()
    local l, now = lobby, Timer.now()
    lobby = nil
    race = {
        id = nextRace, track = l.track, laps = l.laps, total = l.laps * #l.track.checkpoints,
        startAt = now + C.countdown, gridAt = now + C.dressing, racers = {}, finishers = 0, lap = 1,
    }
    nextRace = nextRace + 1
    local names = {}
    for i, p in ipairs(l.order) do
        local had = savedZones(l.track, p)
        race.racers[p] = {
            name = name(p), next = 1, times = {}, key = zoneKey(l.track, p),
            had = had,                        -- their best through each zone before this race,
            mine = { table.unpack(had) },     -- with this race's,
            zones = {},                       -- and in this race alone
            from = Players.position(p),       -- put back there after it: no two were in one place
        }
        for z in ipairs(had) do race.racers[p].zones[z] = false end
        names[i] = name(p)
    end
    for i, p in ipairs(l.order) do
        race.racers[p].slot = i
        Net.toClient(p, "races:start", {
            race = race.id, track = l.track.id, laps = l.laps, slot = i,
            startAt = race.startAt, startIn = C.countdown, racers = names, you = p,
        })
    end
    tellState()
    Log.info(("race %d on %s, %s: %s"):format(race.id, l.track.name, laps(l.track, l.laps), table.concat(names, ", ")))
end

-- The race --------------------------------------------------------------------

-- Once the clients have had a moment to put this circuit's barriers out, so no
-- car lands in one that is about to go.
local function toGrid()
    race.gridAt = nil
    for p, r in pairs(race.racers) do
        if online[p] and not r.out then
            local g = race.track.grid[r.slot]
            Players.teleport(p, { x = g.x, y = g.y, z = g.z + 0.5, heading = g.h })
        end
    end
end

local function checkpoint(r, index)
    local cps = r.track.checkpoints
    return index <= r.total and cps[(index - 1) % #cps + 1] or nil
end

-- The fastest lap they have done and which it was, or nil.
local function bestLap(r)
    local per, fastest, which = #race.track.checkpoints, nil, nil
    for n = 1, race.laps do
        local done = r.times[n * per]
        if not done then break end
        local ms = done - (r.times[(n - 1) * per] or race.startAt)
        if not fastest or ms < fastest then fastest, which = ms, n end
    end
    return fastest, which
end

-- How long they took through a zone of a lap, once they are out of it.
local function zoneTime(r, lap, z)
    local ends, base = race.track.zones, (lap - 1) * #race.track.checkpoints
    local from, to = base + (ends[z - 1] or 0), base + ends[z]
    return r.times[to] - (r.times[from] or race.startAt)
end

-- Whether a time is the fastest through a zone in this race, when others have
-- been through it: alone, anyone is the fastest.
local function fastest(player, z, ms)
    local others = false
    for p, r in pairs(race.racers) do
        if p ~= player and r.zones[z] then
            if r.zones[z] <= ms then return false end
            others = true
        end
    end
    return others
end

local function keepZones(r)
    if not r.better then return end
    r.better = nil
    Store.set(r.key, Json.encode(r.mine))
end

-- They passed a checkpoint: if a zone ends there, their time through it.
local function zoneDone(player, r, index)
    local per = #race.track.checkpoints
    local lap, gate = (index - 1) // per + 1, (index - 1) % per + 1
    for z, ends in ipairs(race.track.zones) do
        if ends == gate then
            local ms, best = zoneTime(r, lap, z), r.mine[z]
            local first = fastest(player, z, ms) and (not r.zones[z] or ms < r.zones[z])
            if not r.zones[z] or ms < r.zones[z] then r.zones[z] = ms end
            if not best or ms < best then r.mine[z], r.better = ms, true end
            if online[player] then
                Net.toClient(player, "races:zone", {
                    race = race.id, zone = z, lap = lap, ms = ms, gap = best and ms - best or nil, first = first,
                })
            end
        end
    end
end

-- Finishers by time, then the rest by checkpoints passed, then by who passed
-- the last one first, then by who is nearest the next.
local function standings()
    local rows = {}
    for player, r in pairs(race.racers) do
        local cp, pos = checkpoint(race, r.next), Players.position(player)
        rows[#rows + 1] = {
            id = player, name = r.name, passed = r.next - 1, finished = r.finished, out = r.out,
            lap = math.min(race.laps, (r.next - 1) // #race.track.checkpoints + 1),
            last = r.times[r.next - 1] or race.startAt,
            far = (cp and pos) and dist(pos, cp) or math.huge,
            x = pos and math.floor(pos.x), y = pos and math.floor(pos.y),
        }
    end
    table.sort(rows, function(a, b)
        if a.finished or b.finished then
            if a.finished and b.finished and a.finished ~= b.finished then return a.finished < b.finished end
            if not (a.finished and b.finished) then return a.finished ~= nil end
            return a.id < b.id
        end
        if (a.out ~= nil) ~= (b.out ~= nil) then return b.out ~= nil end
        if a.passed ~= b.passed then return a.passed > b.passed end
        if a.last ~= b.last then return a.last < b.last end
        if a.far ~= b.far then return a.far < b.far end
        return a.id < b.id
    end)
    for i, row in ipairs(rows) do
        row.place, row.last, row.far = i, nil, nil
    end
    return rows
end

local function tellRacers(event, data)
    for player, r in pairs(race.racers) do
        if online[player] and not r.left then Net.toClient(player, event, data) end
    end
end

-- Each racer gets how far the others are from them: the time between the two at
-- the last checkpoint both have passed. Minus is ahead of them.
local function tellStandings(now)
    local rows = standings()
    for player, me in pairs(race.racers) do
        if online[player] and not me.left then
            for _, row in ipairs(rows) do
                local r = race.racers[row.id]
                local k = math.min(me.next, r.next) - 1
                row.gap = row.id ~= player and k > 0 and r.times[k] - me.times[k] or nil
            end
            Net.toClient(player, "races:standings", {
                race = race.id, rows = rows, endsIn = race.ends and math.max(0, race.ends - now),
            })
        end
    end
end

-- After the race, or once they have given up.
local function putBack(player, r)
    if C.back and r.from and online[player] and not r.back and not race.gridAt then
        r.back = true
        back[player] = { at = Timer.now() + C.back, to = r.from }
    end
end

local function returns(now)
    for player, b in pairs(back) do
        if now >= b.at then
            back[player] = nil
            if online[player] and not inLobby(player) and not (race and race.racers[player] and not race.racers[player].left) then
                Players.teleport(player, { x = b.to.x, y = b.to.y, z = b.to.z + 0.5, heading = b.to.h })
            end
        end
    end
end

local function over(why)
    local rows = standings()
    local won = rows[1] and rows[1].finished
    for _, row in ipairs(rows) do
        local r = race.racers[row.id]
        row.best, row.zones = bestLap(r), r.zones
        keepZones(r)
        row.gap = row.finished and row.place > 1 and row.finished - won or nil
    end
    local top = best(race.track, race.laps)[1]
    tellRacers("races:over", {
        race = race.id, why = why, track = race.track.name, id = race.track.id, laps = race.laps, results = rows,
        record = top and { name = top.name, ms = top.ms, new = race.record == true },
    })
    Log.info(("race %d over: %s"):format(race.id, why))
    for player, r in pairs(race.racers) do putBack(player, r) end
    race = nil
    tellState()
end

local function checkOver(now)
    local left = 0
    for _, r in pairs(race.racers) do
        if not r.finished and not r.out then left = left + 1 end
    end
    if left == 0 then
        over(race.finishers > 0 and "everyone is in" or "nobody finished")
    elseif race.ends and now >= race.ends then
        over("time is up")
    elseif now >= race.startAt + C.maxRace then
        over("the race ran too long")
    end
end

local function pass(player, index, t)
    local r = race.racers[player]
    r.times[index], r.next, r.pending = t, index + 1, nil
    local lap = math.min(race.laps, index // #race.track.checkpoints + 1)
    if lap > race.lap then
        race.lap = lap
        tellState()
    end
    zoneDone(player, r, index)
    if index < race.total then return end
    keepZones(r)
    r.finished = t - race.startAt
    race.finishers = race.finishers + 1
    race.ends = race.ends or Timer.now() + C.finishWindow
    local how = record(race.track, race.laps, player, r.finished)
    if how == "record" then race.record = true end
    Log.info(("race %d: %s finished in %s"):format(race.id, r.name, clock(r.finished)))
    local rows = standings()
    local fast, which = bestLap(r)
    local done = { race = race.id, id = player, name = r.name, ms = r.finished, best = fast, how = how, zones = {} }
    for z in ipairs(race.track.zones) do    -- of that lap
        local ms = zoneTime(r, which, z)
        done.zones[z] = { ms = ms, gap = r.had[z] and ms - r.had[z] or nil, first = fastest(player, z, ms) }
    end
    for i, row in ipairs(rows) do
        if row.id == player then done.place = i end
    end
    if done.place > 1 then done.behind = { name = rows[1].name, ms = r.finished - rows[1].finished } end
    tellRacers("races:finished", done)
    checkOver(Timer.now())
end

local function out(player, why)
    local r = race and race.racers[player]
    if not r or r.left then return false end
    r.left = true
    keepZones(r)
    putBack(player, r)
    if online[player] then Net.toClient(player, "races:left") end
    if not r.finished and not r.out then
        r.out = why
        tellRacers("races:out", { race = race.id, id = player, name = r.name, why = why })
    end
    checkOver(Timer.now())
    return true
end

Net.expose("races:checkpoint", { args = { "integer", "integer", "number" }, rate = "20/s" })
Events.on("races:checkpoint", function(ctx, id, index, at)
    local r = race and race.id == id and race.racers[ctx.source]
    if not r or r.finished or r.out or index ~= r.next then return end
    local now = Timer.now()
    if now < race.startAt then return end
    local cp, pos = checkpoint(race, index), Players.position(ctx.source)
    if not cp or not pos or dist(pos, cp) > cp.r + C.tolerance then
        Log.info(("race %d: %s's checkpoint %d refused: %s"):format(id, r.name, index,
            pos and cp and ("%.0f m away"):format(dist(pos, cp)) or "position unknown"))
        return
    end
    -- Not before the start or the last checkpoint, not from the future, and not
    -- much older than now, or a client could claim any time it liked.
    if at ~= at or at > now + 50 then at = now end
    at = math.max(at, now - C.lateReport)
    pass(ctx.source, index, math.max(math.floor(at), r.times[index - 1] or race.startAt))
end)

Net.expose("races:facing", { args = { "integer", "number" }, rate = "2/s" })
Events.on("races:facing", function(ctx, id, h)
    local r = race and race.id == id and race.racers[ctx.source]
    if r and r.from and h > -10 and h < 10 then r.from.h = h end
end)

-- What players ask for ----------------------------------------------------------

Net.expose("races:host", { args = { "string", "integer" }, rate = "2/s" })
Events.on("races:host", function(ctx, id, n)
    local p, track = ctx.source, byId[id]
    if not track or n < 1 or n > C.maxLaps then return end
    if track.oneway then n = 1 end
    if race then return say(p, "A race is on. Wait until it is over.") end
    if lobby then return say(p, "A race is being set up already. Press E to join it.") end
    local at = Players.position(p)
    if not at then return end
    lobby = { track = track, laps = n, closes = Timer.now() + C.lobby, order = { p }, start = at, at = { [p] = at } }
    tellState()
    for other in pairs(online) do
        if other ~= p then
            say(other, ("%s is setting up a race: %s, %s. Drive to the mark on the map to join."):format(name(p), track.name, laps(track, n)))
        end
    end
end)

Net.expose("races:join", { rate = "2/s" })
Events.on("races:join", function(ctx)
    local p = ctx.source
    if not lobby or inLobby(p) then return end
    if #lobby.order >= #lobby.track.grid then return say(p, "The grid is full.") end
    local at = near(p, lobby.start, 2 * C.radius + 10)
    if not at then return say(p, "You are too far from the start.") end
    lobby.at[p] = at
    lobby.order[#lobby.order + 1] = p
    tellState()
end)

Net.expose("races:go", { rate = "2/s" })
Events.on("races:go", function(ctx)
    if lobby and lobby.order[1] == ctx.source then start() end
end)

Net.expose("races:leave", { rate = "2/s" })
Events.on("races:leave", function(ctx)
    if not leaveLobby(ctx.source) then out(ctx.source, "gave up") end
end)

Net.expose("races:best", { args = { "string", "integer" }, rate = "10/s" })
Events.on("races:best", function(ctx, id, n)
    local track = byId[id]
    if not track or n < 1 or n > C.maxLaps then return end
    local rows = {}
    for i, b in ipairs(best(track, n)) do rows[i] = { name = b.name, ms = b.ms, me = b.who == whoIs(ctx.source) } end
    Net.toClient(ctx.source, "races:best", { track = id, laps = n, rows = rows })
end)

-- A client that has just started its half.
Net.expose("races:hello", { rate = "2/s" })
Events.on("races:hello", function(ctx)
    online[ctx.source] = true
    local s = state(Timer.now())
    s.you = ctx.source
    Net.toClient(ctx.source, "races:state", s)
end)

Events.on("player:dropped", function(_, player)
    online[player], back[player] = nil, nil
    if not leaveLobby(player) then out(player, "left the server") end
end)

Commands.register {
    name = "race",
    help = "/race leave: gives up the race you are in",
    params = { { name = "action", type = "string" } },
    run = function(ctx, args)
        if args.action ~= "leave" then return say(ctx.source, "Use /race leave.") end
        if not leaveLobby(ctx.source) and not out(ctx.source, "gave up") then
            say(ctx.source, "You aren't in a race.")
        end
    end,
}

-- The loop ------------------------------------------------------------------------

local function tick(now)
    if lobby then
        for i = #lobby.order, 1, -1 do
            local p = lobby.order[i]
            if not near(p, lobby.at[p], C.radius + 40) then
                say(p, "You left the start, so you are out of the race.")
                leaveLobby(p)
                if not lobby then break end
            end
        end
        if lobby and now >= lobby.closes then start() end
    end
    returns(now)
    if race and race.gridAt and now >= race.gridAt then toGrid() end
    if race and now >= race.startAt then
        for player, r in pairs(race.racers) do
            local cp, pos = checkpoint(race, r.next), Players.position(player)
            if cp and not r.finished and not r.out then
                -- The server sees it too, should the client's report be lost.
                if r.pending and r.pending.index == r.next then
                    if now - r.pending.at >= 1500 then pass(player, r.next, r.pending.at) end
                elseif pos and dist(pos, cp) <= cp.r then
                    r.pending = { index = r.next, at = now }
                end
            end
            if not race then return end
        end
        checkOver(now)
        if race then tellStandings(now) end
    end
end

Thread.spawn(function()
    while true do
        tick(Timer.now())
        Thread.sleep(500)
    end
end)

-- For tests/run.lua only.
if RACES_TEST then RACES_TEST.serverTick, RACES_TEST.lobby = tick, function() return lobby end end
