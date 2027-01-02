# Races

Multiplayer races for gta6-ugc-mp servers, on the game's own race tracks.

Drive any vehicle to one of the game's own race blips and press E. Pick a track and the
number of laps. The start is marked on everyone's map, and others can join there with E.
The race starts after a minute, or when the player who set it up presses E again. Cars are
put on the grid and held until the start. `/race leave` gives up. Afterwards everyone is put
back where they set off from.

- Forty tracks from fifteen starts, each with the ones the game itself races from there:
  Gellhorn Raceway (five circuits both ways, and a sixth), Boone Speedway, Ambrosia Raceway,
  the Mud Club, eight off-road races and nine street races. Nine run from A to B, the rest
  in laps.
- The game's own starting grids and barriers. The barriers are put out for everyone on the
  server and taken away after the race.
- During a race: an arrow to the next gate, the list of racers with the gap to each, a live
  track map and your speed. A warning when you miss a gate or drive the wrong way.
- Each lap, or the whole way from A to B, is timed in four zones: your time, your average speed and how far off your best
  you were. Green beats your best, purple is the fastest in the race. Your best zones are
  kept for each track.
- After it: everyone's time, gap, best lap and best zones, and the track record. E closes the results.
- Distances and speeds follow the game's own setting, metric or not.
- 6 to 16 racers, by the size of the grid. One race at a time.
- Traffic isn't cleared, so street races have cars in the way.
- The server times the race and checks every checkpoint against where the player is.
- The ten best times for each track and number of laps are kept, one a player.

Settings are in `config.lua`.

`tracks.lua` and `ui/maps.js` are made by `tools/make_tracks.py`.
`lua tests/run.lua` races two simulated players (Lua 5.4).

The font is Barlow Semi Condensed, under the SIL Open Font License (`ui/fonts/Barlow-OFL.txt`).
