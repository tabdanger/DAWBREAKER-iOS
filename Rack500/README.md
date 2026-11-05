# DAWBREAKER 500 RACK

DAWBREAKER's 500-series modules as their own iPad app: a standalone player and an AUv3
effect in the same download.

- **Standalone:** import a song or stem (IMPORT, or drop audio into Files › On My iPad ›
  500 RACK › Audio), play / pause / stop / loop, tap or drag the waveform to move through it,
  set the BPM the synced modules follow. The IN and OUT columns show stereo LED ladders with
  peak hold and a clip mark (tap to clear), the OUT column a VU, and each has its gain knob.
- **AUv3:** "Danger Audio: 500 RACK" under Effects in any AUv3 host (Logic Pro for iPad,
  GarageBand, AUM, Cubasis…). The host saves the rack with the song, its automation lanes
  see every module knob, Dry/Wet and bypass, and the factory chains show up as presets.
- **The rack:** eight bays. Each loaded bay shows the module's own DAWBREAKER face, with the
  same animations (lamps, needles, reels, the scope, gain-reduction meters) driven by the real
  DSP, plus an IN key and a Dry/Wet slider. Tap an empty bay for the module list; the bay's
  ⋯ menu replaces, resets, moves or removes. CHAINS loads DAWBREAKER's factory chains; UNDO /
  REDO cover every edit; SAVE / OPEN keep racks as `.rack500` files (standalone).

## How the code is shared

`DAWBREAKER.swiftpm` stays the only original of the module DSP, the parameter map, the faces
and the hardware controls. `Rack500/generate.py` copies those files into `Rack500/build`
unchanged (and cuts a few single declarations, such as `ChannelMeter` and `SlotNode`, out of
DAWBREAKER files the rack does not compile). Fix a module in DAWBREAKER and the rack gets the
fix on its next build.

```
Rack500/
  generate.py        copies the reused DAWBREAKER code and face art into build/
  project.yml        XcodeGen: the app (DAWBREAKER500) and the AUv3 (DAWBREAKER500AU)
  Shared/            the rack, compiled into both targets
    RackEngine.swift     realtime: trim → 8 × SlotNode → output; snapshot hand-over, mailbox, meters
    RackSession.swift    the edit funnel the faces talk to (named Session for them), undo
    RackDisplayClock.swift  the display link and meter ballistics (named DisplayClock for the faces)
    RackAudioUnit.swift  the AUAudioUnit: busses, render, parameter tree, presets, saved state
    RackView.swift       the rack screen; ModulePicker.swift the module list
    RackState.swift      the rack as a value (files, host state, factory chains)
    RackSelfTest.swift   launch self-test in debug builds
    Bridge/              tiny stand-ins for DAW types the reused files name in passing
  App/               standalone: player (AVAudioEngine + the AU in-process), transport bar, files
  AUv3/              the extension's view controller
```

## Build

```
python3 Rack500/generate.py
xcodegen generate --spec Rack500/project.yml
open Rack500/DAWBREAKER500.xcodeproj        # or the Codemagic "500 RACK build check" workflow
```

Swift Playgrounds can't build an app extension, so the rack builds with Xcode or Codemagic,
not on the iPad. Bundle IDs: `com.tabdnger.dawbreaker500` (app) and
`com.tabdnger.dawbreaker500.rack` (AUv3). AU codes: type `aufx`, subtype `d5rk`, manufacturer
`Dngr`.
