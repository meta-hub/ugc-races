-- Settings for races, on both sides. Times are in milliseconds, distances in metres.
CONFIG = {
    -- Where races are set up: the game's own race blips. place is the game's id of each, and the
    -- tracks are the ones its race script runs from there. The client finds where they are.
    venues = {
        -- Gellhorn Raceway
        { place = 0xDA361677, tracks = { "c1r", "c2r", "c3r", "c4r", "c6" } },
        { place = 0xC36784C5, tracks = { "c1", "c3", "c5" } },
        { place = 0xB0205E37, tracks = { "c2", "c4", "c5r" } },
        -- Boone Speedway, Ambrosia Raceway and the Mud Club
        { place = 0x1B03AFDE, tracks = { "b1", "b2" } },
        { place = 0x73E22A37, tracks = { "a1", "a2" } },
        { place = 0x534DE859, tracks = { "m1", "m2" } },
        { place = 0xF13DBBB8, tracks = { "m3", "m4", "m5", "m6", "m7", "m8" } },
        -- Off-road
        { place = 0xDB708E85, tracks = { "o1", "o2" } },
        { place = 0x050B44DA, tracks = { "o3", "o4" } },
        { place = 0x09F8E7C5, tracks = { "o5", "o6" } },
        { place = 0xABA2F237, tracks = { "o7", "o8" } },
        -- Street
        { place = 0x4881B612, tracks = { "s1", "s2", "s3" } },
        { place = 0x2B7C98DD, tracks = { "s4", "s5" } },
        { place = 0x87DB2458, tracks = { "s6", "s7" } },
        { place = 0x56B5FE57, tracks = { "s8", "s9" } },
    },
    -- How close to one a player has to be.
    radius = 35,
    -- How long the others have to join once a race is set up. Who set it up can start it sooner.
    lobby = 60000,
    -- From the cars being put on the grid to the start. They are held still until then.
    countdown = 10000,
    -- How long the clients have to change the track's barriers before the cars are put on the grid.
    dressing = 1500,
    -- How long the others have to finish once the winner is in.
    finishWindow = 90000,
    -- Longest a race can last.
    maxRace = 40 * 60000,
    maxLaps = 10,
    -- How much further from a checkpoint the server may see a player who says they
    -- passed it: it sees them a sample late, and fast cars cover ground.
    tolerance = 30,
    -- How much earlier than the server hears it a client may say it passed a checkpoint.
    lateReport = 1000,
    -- Each track keeps this many best times, for each number of laps.
    bestTimes = 10,
    -- How long the results stay up.
    results = 20000,
    -- How long after a race its racers are put back where they set off from, vehicle and all.
    -- false leaves them on the track.
    back = 4000,
    blipStyle = "BLIP_STYLE_OBJECTIVE",
}
