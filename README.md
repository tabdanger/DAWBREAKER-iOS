# DAWBREAKER

An original multitrack DAW for iPad by Danger Audio: an analog-console mixer with an
eight-slot effect rack on every track, stock instruments and effects with hardware-style
faces, and meters that only ever show what the audio engine measured.

The app includes audio and MIDI recording, arrangement and automation, a piano roll,
the Step Sequencer, a searchable Library, AUv3 hosting, stock instruments and effects,
project recovery, and mix export. Recent additions include LOCKSMITH chord generation,
1,700 factory MIDI patterns, the Spatial theme, and DEFUSE resonance suppression.

See the [feature list](docs/FEATURES.md) for implemented features and open decisions,
the [status log](docs/STATUS.md) for changes and device checks, and the
[code guide](DAWBREAKER.swiftpm/CODE_GUIDE.md) before editing. Feature shipping labels
record the previous build status; they do not verify a new TestFlight upload.

## Open it

- On the iPad: open `DAWBREAKER.swiftpm` in Swift Playgrounds and press Run. Requires
  iPadOS 16 or later; supports resizable windows and external displays.
- Codemagic's **DAWBREAKER build check** compiles an unsigned iPad Release build.
  **DAWBREAKER error map** uses the generated Xcode project and reports compile errors.
  Pushes to `claude/*` and `codex/*` select the unsigned error-map workflow.
  **DAWBREAKER check** reads App Store Connect status.
- **DAWBREAKER TestFlight** signs and uploads. Its configuration triggers on pushes to
  `main`, so pushing there can publish a build. Use a working branch for changes;
  TestFlight and App Store uploads require explicit approval. Build-service webhook
  delivery and new uploads must be checked separately.

## Run the checks

From the repository root, use `sh tools/check.sh` to run every portable check, or name
the suites to run. The runner collects failures and retains a log for each suite plus
`summary.txt`; it prints the log directory when it starts.

```sh
sh tools/check.sh --list
sh tools/check.sh waveform headerknobs defuse
sh tools/check.sh --swiftc /path/to/swiftc --log-dir /tmp/dawbreaker-checks
```

Swift checks require a Swift compiler. These checks cover portable model and DSP code;
the full iPad app needs Xcode, followed by the device checks recorded in the status log.

## Layout

```
DAWBREAKER.swiftpm/     the app (the only thing Swift Playgrounds opens)
  Catalog/              the one parameter map and the effect catalog
  Model/                project value, files, undo, the session edit funnel
  Engine/               realtime audio
  UI/                   SwiftUI console, rack drawer, controls, display clock
  Tests/                launch self-test (debug builds)
  CODE_GUIDE.md         read this first
Design/Reference/       the 18 approved mockups from the handoff
docs/HANDOFF_BRIEF.txt  the complete implementation brief, as text
docs/FEATURES.md        feature inventory and open decisions
docs/STATUS.md          chronological changes and manual checks
docs/SIGNAL_PATH.md     tap points, dry/wet laws, threads
tools/                 portable regression and DSP checks
```

## Ground rules

RACK is a button on every mixer track, never a page. Every track starts with eight empty
slots. Every module has a Dry/Wet slider. Animation reflects real DSP, MIDI or transport
state; audio never waits for graphics. Processor descriptions state their implemented
behaviour without claiming exact hardware emulation.

Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
