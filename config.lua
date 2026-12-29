-- Settings for races, on both sides. Times are in milliseconds, distances in metres.
CONFIG = {
    -- Where races are set up: the game's own race blips. place is the game's id of each, and the
    -- circuits are the ones its race script runs from there. The client finds where they are.
    venues = {
        { place = 0xDA361677, tracks = { "c1r", "c2r", "c3r", "c4r" } },
        { place = 0xC36784C5, tracks = { "c1", "c3", "c5" } },
        { place = 0xB0205E37, tracks = { "c2", "c4", "c5r" } },
    },
    -- How close to one a player has to be.
    radius = 35,
    -- The middle of the site the venues are on, and how far from it the server lets a race be set
    -- up. Should the game's blips not be found, every circuit is raced from the middle.
    hub = { x = -6764.0, y = 2162.0, z = 17.6, site = 600 },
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
    blipStyle = "BLIP_STYLE_OBJECTIVE",
}
