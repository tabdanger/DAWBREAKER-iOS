// Copyright © 2026 Tyrone Dangerfield. All rights reserved. DAWBREAKER™ is a trademark of Tyrone Dangerfield.
import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A file representation keeps the movie on disk even when Photos retrieves it from iCloud.
private struct ChopPickedMovie: Transferable {
    let url: URL
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            if let message = ImportLimits.refusal(received.file, kind: .audio, checkExtension: false) {
                throw ChopMediaImport.Failure(message)
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: url)
            return Self(url: url, name: received.file.deletingPathExtension().lastPathComponent)
        }
    }
}

struct ChopLinkImport: View {
    let instance: KitInstance
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var originalLink = ""
    @State private var videoID: String?
    @State private var photo: PhotosPickerItem?
    @State private var picking = false
    @State private var pickingFolder = false
    @State private var job: Job?
    @State private var error: String?

    private struct Job: Identifiable {
        enum Source { case link(URL), lookup(String), file(URL), folder(URL), photos(PhotosPickerItem) }
        let source: Source
        let id = UUID()
    }

    var body: some View {
        NavigationStack {
            Form {
                if let videoID {
                    Section {
                        PhotosPicker(selection: $photo, matching: .videos, preferredItemEncoding: .current) {
                            Label("Choose video from Photos", systemImage: "photo")
                        }
                        Button("Choose original from Files") { pickingFolder = false; picking = true }
                        Link("Open this video in YouTube Studio", destination: URL(string: "https://studio.youtube.com/video/\(videoID)/edit")!)
                    } header: { Text("Source for this video") } footer: {
                        Text("Choose your original or a copy saved from YouTube Studio. Karate will remember the WAV for this link.")
                    }
                    Section {
                        urlField("Direct link to your original", text: $originalLink)
                        Button("Convert original to WAV") { submit(originalLink, original: true) }
                            .disabled(originalLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Section {
                        Button("Connect originals folder") { pickingFolder = true; picking = true }
                    } footer: {
                        Text("For one-paste imports, keep originals in this folder named \(videoID).mp4 or Title [\(videoID)].mov. Karate matches each link by its video ID.")
                    }
                } else {
                    Section {
                        urlField("YouTube or direct media link", text: $link)
                        Button("Import link") { submit(link, original: false) }
                            .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } footer: { Text("Videos you own become a WAV and 16 playable chops.") }
                    if let file = instance.model.extras.strings["file"], file.hasPrefix("QuickSampler-"), file.lowercased().hasSuffix(".wav") {
                        ShareLink(item: ChopAudio.audioFolder.appendingPathComponent(file)) {
                            Label("Share current WAV", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                if let error { Text(error).accessibilityLabel("Import error. " + error) }
                if job != nil { ProgressView("Preparing sample…") }
            }
            .disabled(job != nil)
            .navigationTitle("Import link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if videoID != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Change link") { videoID = nil; error = nil; originalLink = "" }.disabled(job != nil)
                    }
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: pickingFolder ? [.folder] : [.movie, .audio]) { result in
                switch result {
                case .success(let url): start(pickingFolder ? .folder(url) : .file(url))
                case .failure(let problem):
                    if (problem as NSError).code != NSUserCancelledError { error = problem.localizedDescription }
                }
            }
            .onChange(of: photo) { item in
                if let item { start(.photos(item)); photo = nil }
            }
            .task(id: job?.id) { if let job { await run(job) } }
        }
    }

    private func urlField(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
    }

    private func submit(_ text: String, original: Bool) {
        guard let url = ChopLink.url(text) else { error = "Enter a web link."; return }
        if let id = ChopLink.videoID(url) {
            guard !original else { error = "Enter the direct URL of the original media file."; return }
            start(.lookup(id))
        } else {
            start(.link(url))
        }
    }

    private func start(_ source: Job.Source) {
        error = nil
        job = Job(source: source)
    }

    @MainActor private func run(_ request: Job) async {
        let previousFile = instance.model.extras.strings["file"]
        var associatedID = videoID
        var created: ChopMediaImport.Sound?
        defer {
            if let created { try? FileManager.default.removeItem(at: created.url) }
            if job?.id == request.id { job = nil }
        }
        do {
            let sound: ChopMediaImport.Sound
            switch request.source {
            case .lookup(let id):
                associatedID = id
                if let cached = ChopMediaImport.remembered(id) {
                    sound = cached
                } else if let matched = try await ChopMediaImport.fromFolder(id) {
                    sound = matched
                    created = matched
                } else {
                    try Task.checkCancellation()
                    videoID = id
                    return
                }
            case .folder(let folder):
                guard let id = associatedID else { return }
                try ChopMediaImport.rememberFolder(folder)
                guard let match = try await ChopMediaImport.fromFolder(id) else {
                    throw ChopMediaImport.Failure("Folder connected. No original matched this video ID.")
                }
                sound = match
                created = sound
            case .link(let url):
                sound = try await ChopMediaImport.download(url, forceWAV: associatedID != nil)
                created = sound
            case .file(let url):
                sound = try await ChopMediaImport.wav(from: url, name: url.deletingPathExtension().lastPathComponent)
                created = sound
            case .photos(let item):
                guard let movie = try await item.loadTransferable(type: ChopPickedMovie.self) else {
                    throw ChopMediaImport.Failure("Photos could not open this video.")
                }
                defer { try? FileManager.default.removeItem(at: movie.url) }
                sound = try await ChopMediaImport.wav(from: movie.url, name: movie.name)
                created = sound
            }
            try Task.checkCancellation()
            guard job?.id == request.id, instance.model.extras.strings["file"] == previousFile else { return }
            if let associatedID { ChopMediaImport.remember(sound, for: associatedID) }
            if previousFile != sound.file {
                ChopWork.of(instance).take(instance, file: sound.file, name: sound.name, asChopBank: true)
            } else if instance.model.values[Chop.mode] != 0 {
                instance.model.set("chop.mode", 0)
            }
            created = nil
            dismiss()
        } catch let problem {
            if !Task.isCancelled, job?.id == request.id { error = problem.localizedDescription }
        }
    }

}
