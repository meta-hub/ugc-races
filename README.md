# Races

Multiplayer races for gta6-ugc-mp servers, on the game's own race tracks.

Drive any vehicle to one of the game's own race blips at the circuit site (near -6764, 2162)
and press E. Pick a circuit and the number of laps. The start is marked on everyone's map,
and others can join there with E. The race starts after a minute, or
when the player who set it up presses E again. Cars are put on the grid and held until
the start. `/race leave` gives up.

- Ten tracks: five circuits of 1.3 to 10 km, each raced both ways. Each of the three blips has
  the ones the game itself races from there.
- The game's own barriers for each circuit are put out for the race, for everyone on the
  server, and taken away after it.
- During a race: an arrow to the next gate, the list of racers with the gap to each, a live
  track map and your speed. A warning when you miss a gate or drive the wrong way.
- Each lap is timed in four zones: your time, your average speed and how far off your best
  you were. Green beats your best, purple is the fastest in the race. Your best zones are
  kept for each track.
- After it: everyone's time, gap, best lap and best zones, and the track record. E closes the results.
- Distances and speeds follow the game's own setting, metric or not.
- Up to 16 racers. One race at a time.
- The server times the race and checks every checkpoint against where the player is.
- The ten best times for each track and number of laps are kept, one a player.

Settings are in `config.lua`.

`tracks.lua` and `ui/maps.js` are made by `tools/make_tracks.py`.
`lua tests/run.lua` races two simulated players (Lua 5.4).

The font is Barlow Semi Condensed, under the SIL Open Font License (`ui/fonts/Barlow-OFL.txt`).
