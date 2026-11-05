// Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
import CoreAudioKit
import SwiftUI
import UIKit

// MARK: - The AUv3 extension's entry point
//
// The host asks this controller for the audio unit (`createAudioUnit`) and, when the user
// opens the plug-in window, for its view: the same rack screen as the standalone app, minus
// the file player (the host plays the audio through the rack).

public class AudioUnitViewController: AUViewController, AUAudioUnitFactory {
    private var audioUnit: RackAudioUnit?
    private var hosting: UIHostingController<RackPluginView>?

    nonisolated public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        // The rack's Session and display clock are main-thread objects: build it there.
        let make: () throws -> RackAudioUnit = {
            try RackAudioUnit(componentDescription: componentDescription, options: [])
        }
        let unit = Thread.isMainThread ? try make() : try DispatchQueue.main.sync(execute: make)
        DispatchQueue.main.async { [weak self] in
            self?.audioUnit = unit
            self?.attachIfReady()
        }
        return unit
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        preferredContentSize = CGSize(width: 1180, height: 680)
        attachIfReady()
    }

    private func attachIfReady() {
        guard isViewLoaded, hosting == nil, let unit = audioUnit else { return }
        let host = UIHostingController(rootView: RackPluginView(unit: unit))
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
        hosting = host
    }
}

/// The plug-in window: the rack screen bound to this audio unit.
struct RackPluginView: View {
    let unit: RackAudioUnit

    var body: some View {
        RackScreen(session: unit.session, clock: unit.clock) {
            EmptyView()
        }
        .preferredColorScheme(.dark)
    }
}
