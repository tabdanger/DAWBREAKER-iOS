#!/usr/bin/env python3
"""Prepares the DAWBREAKER 500 RACK build (standalone app + AUv3) from DAWBREAKER.swiftpm.

Run from the repository root, then `xcodegen generate --spec Rack500/project.yml`.

DAWBREAKER.swiftpm stays the only original of the 500-series code. This script copies the
module DSP, the parameter map, the faces (with their animations), the hardware controls and
the palette into Rack500/build/Reused, unchanged. A few small declarations the faces need
live in big DAWBREAKER files that the rack must not compile (the DAW's Session, its display
clock, the rack drawer...); those single declarations are cut out verbatim by name into
Rack500/build/Reused/Extracted.swift. Everything else the rack needs is its own code in
Rack500/Shared, Rack500/App and Rack500/AUv3.

If a copied file starts to need a DAWBREAKER type that is not here, the build check fails
with "cannot find 'X' in scope": add the file to FILES, or the declaration to EXTRACT, or a
small stand-in to Rack500/Shared/Bridge.
"""
import os
import re
import shutil
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PACKAGE_DIR = os.path.join(ROOT, "DAWBREAKER.swiftpm")
OUT = os.path.join(ROOT, "Rack500", "build")

# Whole files, copied as they are.
FILES = [
    # The one parameter map, the effect catalog, factory chains
    "Catalog/ParameterMap.swift",
    "Catalog/EffectCatalog.swift",
    "Catalog/FactoryChains.swift",
    # Every 500-series module's DSP
    "Catalog/Modules/ModuleBase.swift",
    "Catalog/Modules/ApprovedModules.swift",
    "Catalog/Modules/DynamicsModules.swift",
    "Catalog/Modules/PitchModules.swift",
    "Catalog/Modules/SpectralModules.swift",
    "Catalog/Modules/TimeModules.swift",
    "Catalog/Modules/ToneModules.swift",
    "Catalog/Modules/VisualModules.swift",
    # DSP building blocks and the realtime helpers
    "Engine/AudioProcessor.swift",
    "Engine/Telemetry.swift",
    "Engine/DSPKit.swift",
    "Engine/FFTConvolver.swift",
    "Engine/RealtimeLock.swift",
    "Model/Scales.swift",
    "Model/Snap.swift",
    # The faces, their lights and animations, the controls and the palette
    "UI/ModuleFace500.swift",
    "UI/ApprovedFaces.swift",
    "UI/ApprovedFaces500.swift",
    "UI/GearFaces.swift",
    "UI/FaceExtras.swift",
    "UI/FaceLights.swift",
    "UI/KnobTurn.swift",
    "UI/Hardware.swift",
    "UI/AnalogKit.swift",
    "UI/VirtualKnob.swift",
    "UI/Palette.swift",
]

# Single top-level declarations cut out of files the rack does not compile.
EXTRACT = [
    ("Model/Project.swift", "MusicalKey"),
    ("Model/Project.swift", "TrackColor"),
    ("Model/Session.swift", "ParameterLive"),
    ("UI/DisplayClock.swift", "MeterPoint"),
    ("UI/DisplayClock.swift", "MeterSettings"),
    ("UI/DisplayClock.swift", "ChannelMeter"),
    ("UI/DisplayClock.swift", "ModuleMeter"),
    ("UI/RackDrawerView.swift", "ParameterKnob"),
    ("UI/RackDrawerView.swift", "ParameterToggle"),
    ("UI/RackDrawerView.swift", "ModuleLevelLamp"),
    ("Engine/AudioGraph.swift", "SlotNode"),
    ("Stock/StockPlugins.swift", "HostClockBox"),
    ("UI/ShellTheme.swift", "ShellTheme"),
    ("Catalog/Modules/MidiModules.swift", "MidiProcessorDescriptor"),
]

# Face art: every fxface_* image the 500-series faces draw.
FACE_ART = "Resources/FXFaces"
# DAWBREAKER's app icon, until the rack has its own (Rack500/Resources/AppIcon.appiconset wins).
APP_ICON = "Resources/Assets.xcassets/AppIcon.appiconset"

DECL = r"^(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|internal|final|indirect)\s+)*(?:class|struct|enum|protocol)\s+{name}\b"


def extract(rel, name):
    """The declaration `name` at the top level of `rel`, with the comment lines above it."""
    lines = open(os.path.join(PACKAGE_DIR, rel), encoding="utf-8").read().split("\n")
    pattern = re.compile(DECL.format(name=re.escape(name)))
    for start, line in enumerate(lines):
        if not pattern.match(line):
            continue
        # One-line declaration: `enum MeterPoint: String { case pre = "PRE", post = "POST" }`
        if line.count("{") and line.count("{") == line.count("}"):
            end = start
        else:
            end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith("}")), None)
            if end is None:
                sys.exit(f"{rel}: {name} has no closing brace at column 0")
        first = start
        while first > 0 and lines[first - 1].lstrip().startswith(("///", "//", "@")):
            first -= 1
        return f"// ---- {name}, from DAWBREAKER.swiftpm/{rel} ----\n" + "\n".join(lines[first:end + 1]) + "\n"
    sys.exit(f"{rel}: no top-level declaration named {name}")


def main():
    reused = os.path.join(OUT, "Reused")
    art = os.path.join(OUT, "FXFaces")
    shutil.rmtree(reused, ignore_errors=True)
    shutil.rmtree(art, ignore_errors=True)
    os.makedirs(reused)

    for rel in FILES:
        target = os.path.join(reused, rel)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        shutil.copyfile(os.path.join(PACKAGE_DIR, rel), target)

    parts = [
        "// Generated by Rack500/generate.py: declarations copied verbatim from DAWBREAKER.swiftpm.\n"
        "// Do not edit; fix the original and run the script again.\n",
        "import Combine\nimport Foundation\nimport SwiftUI\nimport UIKit\n",
    ]
    parts += [extract(rel, name) for rel, name in EXTRACT]
    with open(os.path.join(reused, "Extracted.swift"), "w", encoding="utf-8") as handle:
        handle.write("\n".join(parts))

    shutil.copytree(os.path.join(PACKAGE_DIR, FACE_ART), art)

    assets = os.path.join(OUT, "Assets.xcassets")
    shutil.rmtree(assets, ignore_errors=True)
    os.makedirs(assets)
    with open(os.path.join(assets, "Contents.json"), "w") as handle:
        handle.write('{\n  "info" : { "author" : "xcode", "version" : 1 }\n}\n')
    own_icon = os.path.join(ROOT, "Rack500", "Resources", "AppIcon.appiconset")
    shutil.copytree(own_icon if os.path.isdir(own_icon) else os.path.join(PACKAGE_DIR, APP_ICON),
                    os.path.join(assets, "AppIcon.appiconset"))
    print(f"Rack500: {len(FILES)} files and {len(EXTRACT)} declarations from DAWBREAKER.swiftpm, "
          f"{len(os.listdir(art))} face images")


if __name__ == "__main__":
    main()
