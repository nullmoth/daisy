# SAGE FPS patch (C&C 3 Tiberium Wars, Kane's Wrath)

The game draws at 60 fps instead of 30; its logic stays at 15 Hz, so game speed, build times and multiplayer timing
are unchanged. This is [CNCStuff/cnc3_fps_patch](https://github.com/CNCStuff/cnc3_fps_patch) (WTFPL; see
`upstream/LICENSE`, `upstream/UPSTREAM`, design notes in `upstream/implementation.md`), applied for DAISY.

**Automatic.** DAISY's build (`tools/build.py`) runs `sage_fps.py bake` on every program it converts; any program that
is not a supported Tiberium Wars or Kane's Wrath exe is left alone. DAISY's loader reads the exe from the game folder
when the game runs, so the baked exe is placed there: DAISY.app writes it into the app's copy of the game (the folder
you converted from is not touched); a rebuild of DAISY's own game copy replaces the exe and keeps the original beside
it as `<exe>.orig`. `DAISY_SAGE_FPS=off` turns it off (and puts the original exe back); `45`, `60` (default), `75` or `90`
picks the rate. 60 suits 60 Hz and 120 Hz screens (vsync is on).

**How.** On Windows the patch is a `dinput8.dll` that rewrites the game's code in memory. DAISY converts the code once,
ahead of time, so the same edits are made to the exe file instead:
1. `host/resolve_host.c` runs the upstream resolver on the Mac: every patch site is found by signature, as upstream does.
2. The upstream hook code is compiled for 32-bit Windows (`i686/daisy_glue.c` stands in for the DLL, its CRT and its
   files) and linked (`coff_link.py`) into two new sections, `.sagefx` and `.sagefd` (`pe_sections.py`).
3. `bake.py` writes the 26 code edits the upstream installer would write, each checked against upstream's expected bytes.
4. At run time the upstream installer runs as usual: it finds every code site already patched (and refuses one that is
   not), and makes its data changes (vtable slots, engine timing fields). Until then, and if it fails, the hooks
   reproduce the stock 30 fps behaviour.

With `PE2_TRACE=1` the game's log shows `sage_fps:` lines (bootstrap, target rate, "FPS patch installed successfully").

**Multiplayer.** Upstream reports that long online matches may desync. On a LAN, every player should run the same
DAISY build (all patched, or all with `DAISY_SAGE_FPS=off`).

Supported: Kane's Wrath 1.02 (EA/Origin 2009, Steam 2012), 1.03; Tiberium Wars 1.09, 1.10.
Tests: `bash tests/run.sh` (they use the KW exe in DAISY's game folder when present).
