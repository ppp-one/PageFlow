//
//  ReadAloudSettingsTab.swift
//  PageFlow
//
//  Settings pane for Read Aloud: the voice, and the voice models that run on this Mac.
//

import SwiftUI
import AppKit
import AVFoundation

struct ReadAloudSettingsTab: View {
    @State private var settingsManager = SettingsManager.shared
    @State private var store = VoiceModelStore.shared
    /// Read when the pane appears and when PageFlow comes to the front, so a
    /// voice just downloaded in System Settings shows up.
    @State private var macVoices: [AVSpeechSynthesisVoice] = []
    @State private var sample = ReadAloudSpeech()
    @State private var sizes: [String: Int64] = [:]
    @State private var addError: String?

    private var languageBases: Set<String> { Set(Locale.preferredLanguages.map(ReadAloudVoice.base)) }

    /// The Mac's voices for the reader's own languages, best first.
    private func loadMacVoices() -> [AVSpeechSynthesisVoice] {
        ReadAloudVoice.installed
            .filter { languageBases.contains(ReadAloudVoice.base($0.language)) }
            .sorted { ($1.quality.rawValue, $0.language, $0.name) < ($0.quality.rawValue, $1.language, $1.name) }
    }

    /// The models' voices for the reader's own languages.
    private var modelVoices: [VoiceModel.Voice] {
        store.voices.filter { languageBases.contains(ReadAloudVoice.base($0.language)) }
    }

    /// A stored voice that is no longer there shows as Automatic.
    private var selection: Binding<String> {
        Binding(
            get: {
                let stored = settingsManager.readAloudVoiceIdentifier ?? ""
                let known = modelVoices.contains { $0.id == stored } || macVoices.contains { $0.identifier == stored }
                return known ? stored : ""
            },
            set: { settingsManager.readAloudVoiceIdentifier = $0.isEmpty ? nil : $0 }
        )
    }

    /// What Automatic takes for the reader's first language.
    private var automaticName: String? {
        let language = Locale.preferredLanguages.first
        if let choice = ReadAloudVoice.modelVoice(for: language, chosen: nil, preferredLanguages: Locale.preferredLanguages,
                                                  models: store.models) {
            return choice.voice.name
        }
        return ReadAloudVoice.voice(for: language, chosen: nil, system: ReadAloudVoice.systemVoiceIdentifier,
                                    preferredLanguages: Locale.preferredLanguages, installed: ReadAloudVoice.installed)?.name
    }

    /// The language of the chosen voice, so the sample is spoken by it.
    private var sampleLanguage: String? {
        let stored = selection.wrappedValue
        let language = modelVoices.first { $0.id == stored }?.language ?? macVoices.first { $0.identifier == stored }?.language
        return (language ?? Locale.preferredLanguages.first).map(ReadAloudVoice.base)
    }

    private var hasNaturalVoice: Bool {
        !store.models.isEmpty || macVoices.contains { $0.quality != .default }
    }

    var body: some View {
        @Bindable var settings = settingsManager

        Form {
            Section {
                Picker("Voice", selection: selection) {
                    Text(automaticName.map { "Automatic (\($0))" } ?? "Automatic").tag("")
                    if !modelVoices.isEmpty {
                        Section("Voice Models") {
                            ForEach(modelVoices) { voice in
                                Text(ReadAloudVoice.label(for: voice)).tag(voice.id)
                            }
                        }
                    }
                    Section("This Mac's Voices") {
                        ForEach(macVoices, id: \.identifier) { voice in
                            Text(ReadAloudVoice.label(for: voice)).tag(voice.identifier)
                        }
                    }
                }

                Picker("Speed", selection: $settings.readAloudSpeed) {
                    ForEach(SettingsManager.readAloudSpeeds, id: \.self) { speed in
                        Text(speed == 1 ? "Normal" : "\(speed.formatted())×").tag(speed)
                    }
                }

                Picker("Pause between sentences", selection: $settings.readAloudSentencePause) {
                    ForEach(SettingsManager.readAloudSentencePauses, id: \.self) { pause in
                        Text(pause == 0 ? "None" : "\(pause.formatted()) s").tag(pause)
                    }
                }

                Button("Play Sample") {
                    sample.stop()
                    sample.speak("This is the voice that reads your documents aloud.", language: sampleLanguage)
                }
            } header: {
                Text("Voice")
            } footer: {
                Text("The speed applies from the next sentence, also while a document is read. "
                    + (hasNaturalVoice ? "" : "No natural voice is installed. Add a voice model below. ")
                    + "Automatic takes a voice model when one speaks the document's language, and the best of this Mac's "
                    + "voices when none does. Siri voices do not show here: macOS does not let other apps use them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            #if LOCAL_VOICE_MODELS
            Section {
                if store.models.isEmpty {
                    Text("No voice model is installed.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.models) { model in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.title)
                            Text(detail(of: model))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove") {
                            sample.stop()
                            store.remove(model)
                        }
                    }
                }

                HStack {
                    Button("Add Model…", action: chooseModel)
                        .disabled(store.isAdding)
                    if store.isAdding {
                        ProgressView()
                            .controlSize(.small)
                        Text("Adding the model…")
                            .foregroundStyle(.secondary)
                    }
                }

                if let addError {
                    Text(addError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Voice Models on This Mac")
            } footer: {
                Text("A voice model makes the speech on this Mac. PageFlow copies the model into its own folder, so you can delete the download.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                ForEach(VoiceModelDownload.all) { download in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(download.title)
                            Text(download.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Link("Download", destination: download.url)
                    }
                }
                Link("More Piper voices and languages…", destination: VoiceModelDownload.allModelsPage)
            } header: {
                Text("Get a Voice Model")
            } footer: {
                Text("1. Click Download. Your browser saves a file that ends in .tar.bz2.\n"
                    + "2. Click Add Model… and choose that file.\n"
                    + "PageFlow has no network access. The download is done by your browser.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            #endif
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onChange(of: store.models) { refreshSizes() }
        .onDisappear { sample.stop() }
    }

    private func refresh() {
        macVoices = loadMacVoices()
        store.reload()
        refreshSizes()
    }

    private func refreshSizes() {
        sizes = Dictionary(uniqueKeysWithValues: store.models.map { ($0.id, VoiceModelStore.size(of: $0)) })
    }

    /// "8 voices · 394 MB".
    private func detail(of model: VoiceModel) -> String {
        let languages = Set(model.voices.map(\.language))
        let voices = model.voices.count == 1
            ? (Locale.current.localizedString(forIdentifier: model.voices[0].language) ?? model.voices[0].language)
            : "\(model.voices.count) voices in \(languages.count) languages"
        guard let size = sizes[model.id] else { return voices }
        return "\(voices) · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
    }

    private func chooseModel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose the downloaded voice model: the .tar.bz2 file, or its folder if you unpacked it."
        panel.prompt = "Add"
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            addError = nil
            Task {
                do {
                    try await store.add(from: url)
                } catch {
                    addError = error.localizedDescription
                }
            }
        }
    }
}
