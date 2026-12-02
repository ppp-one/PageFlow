//
//  VoiceModels.swift
//  PageFlow
//
//  Voice models for Read Aloud that run on this Mac: what a model folder
//  holds, and the folder in the app's container where the reader's models
//  are kept. The reader downloads a model in the browser and adds the file
//  here; PageFlow itself never uses the network.
//
//  The model is run by sherpa-onnx (VoiceModelSpeech.swift).
//

import AppKit
import Foundation
import Observation

/// A voice model folder, and the voices in it.
nonisolated struct VoiceModel: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        /// Kokoro v1.0: one model, many voices in several languages.
        case kokoro
        /// A Piper voice: one model, one voice.
        case piper
    }

    struct Voice: Identifiable, Hashable, Sendable {
        /// The model's folder name.
        let model: String
        /// The voice's number in the model.
        let speaker: Int
        /// "Emma".
        let name: String
        /// "en-GB".
        let language: String
        /// "female", or a Piper voice's quality ("high").
        let detail: String

        /// What Settings stores. A Mac voice's identifier never starts like this.
        var id: String { "\(VoiceModel.identifierPrefix)\(model)#\(speaker)" }
    }

    static let identifierPrefix = "model:"

    let directory: URL
    let kind: Kind
    /// The model file's name in `directory`.
    let modelFile: String
    let voices: [Voice]

    var id: String { directory.lastPathComponent }

    var title: String {
        switch kind {
        case .kokoro: "Kokoro"
        case .piper: "Piper \(voices.first?.name ?? id)"
        }
    }

    /// Nil when the folder is not a model PageFlow can run.
    init?(directory: URL) {
        let fileManager = FileManager.default
        func has(_ name: String) -> Bool { fileManager.fileExists(atPath: directory.appendingPathComponent(name).path) }
        guard has("tokens.txt"), has("espeak-ng-data"),
              let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return nil }
        let models = names.filter { $0.hasSuffix(".onnx") }.sorted()
        let folder = directory.lastPathComponent

        if has("voices.bin") {
            // The quantized ("int8") Kokoro is slower than speech on a Mac; only the full model is used.
            guard models.contains("model.onnx"),
                  let size = (try? fileManager.attributesOfItem(atPath: directory.appendingPathComponent("voices.bin").path))?[.size] as? Int,
                  size == Self.kokoroVoices.count * Self.kokoroBytesPerVoice else { return nil }
            self.directory = directory
            kind = .kokoro
            modelFile = "model.onnx"
            voices = Self.kokoroVoices.enumerated().compactMap { index, code in
                Self.kokoroVoice(code, speaker: index, model: folder)
            }
        } else if models.count == 1, let voice = Self.piperVoice(file: models[0], model: folder) {
            self.directory = directory
            kind = .piper
            modelFile = models[0]
            voices = [voice]
        } else {
            return nil
        }
    }

    // MARK: - Kokoro

    /// Kokoro v1.0's voices in the model's order (sherpa-onnx's `kokoro-multi-lang-v1_0`).
    /// The first letter is the language, the second the speaker's sex.
    private static let kokoroVoices = [
        "af_alloy", "af_aoede", "af_bella", "af_heart", "af_jessica", "af_kore", "af_nicole", "af_nova", "af_river",
        "af_sarah", "af_sky", "am_adam", "am_echo", "am_eric", "am_fenrir", "am_liam", "am_michael", "am_onyx",
        "am_puck", "am_santa", "bf_alice", "bf_emma", "bf_isabella", "bf_lily", "bm_daniel", "bm_fable", "bm_george",
        "bm_lewis", "ef_dora", "em_alex", "ff_siwis", "hf_alpha", "hf_beta", "hm_omega", "hm_psi", "if_sara",
        "im_nicola", "jf_alpha", "jf_gongitsune", "jf_nezumi", "jf_tebukuro", "jm_kumo", "pf_dora", "pm_alex",
        "pm_santa", "zf_xiaobei", "zf_xiaoni", "zf_xiaoxiao", "zf_xiaoyi", "zm_yunjian", "zm_yunxi", "zm_yunxia",
        "zm_yunyang", "em_santa",
    ]
    /// One voice in `voices.bin`: 510 styles of 256 floats.
    private static let kokoroBytesPerVoice = 510 * 256 * 4

    /// The languages of Kokoro that PageFlow reads. Hindi, Japanese and
    /// Chinese need more files and rules than a line of text.
    private static let kokoroLanguages: [Character: String] = [
        "a": "en-US", "b": "en-GB", "e": "es-ES", "f": "fr-FR", "i": "it-IT", "p": "pt-BR",
    ]

    /// The voice Automatic takes for a language, where Kokoro has more than one.
    static let kokoroDefaults = ["en-GB": "Emma", "en-US": "Heart"]

    private static func kokoroVoice(_ code: String, speaker: Int, model: String) -> Voice? {
        let parts = code.split(separator: "_")
        guard parts.count == 2, parts[0].count == 2, let language = kokoroLanguages[code.first ?? " "] else { return nil }
        return Voice(model: model, speaker: speaker, name: parts[1].capitalized, language: language,
                     detail: parts[0].last == "f" ? "female" : "male")
    }

    /// How sherpa-onnx turns a Kokoro voice's text into sounds: word lists
    /// for English, and for the other languages the language's own rules.
    func kokoroText(for voice: Voice) -> (lexicons: [String], language: String) {
        switch voice.language {
        case "en-US": (["lexicon-us-en.txt"], "")
        case "en-GB": (["lexicon-gb-en.txt"], "")
        case "pt-BR": ([], "pt-br")
        default: ([], String(voice.language.prefix(2)))
        }
    }

    // MARK: - Piper

    /// "en_GB-cori-high.onnx": English (UK), Cori, high.
    private static func piperVoice(file: String, model: String) -> Voice? {
        let stem = file.dropLast(".onnx".count)
        let parts = stem.split(separator: "-", maxSplits: 1)
        let locale = parts.first?.split(separator: "_") ?? []
        guard parts.count == 2, locale.count == 2, (2...3).contains(locale[0].count), locale[1].count == 2 else { return nil }
        var name = parts[1].split(separator: "-").map(String.init)
        let qualities = ["x_low", "low", "medium", "high"]
        let quality = name.last.flatMap { qualities.contains($0) ? $0 : nil }
        if quality != nil { name.removeLast() }
        guard !name.isEmpty else { return nil }
        return Voice(model: model, speaker: 0,
                     name: name.joined(separator: " ").replacingOccurrences(of: "_", with: " ").capitalized,
                     language: "\(locale[0].lowercased())-\(locale[1].uppercased())",
                     detail: quality?.replacingOccurrences(of: "_", with: " ") ?? "")
    }
}

/// A model the Settings page links to.
struct VoiceModelDownload: Identifiable {
    let title: String
    let detail: String
    let file: String

    var id: String { file }
    /// The models' own release page of the sherpa-onnx project.
    var url: URL { URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/\(file)")! }

    static let all = [
        VoiceModelDownload(title: "Kokoro",
                           detail: "The most natural. 350 MB. English (UK and US), French, Italian, Spanish, Portuguese.",
                           file: "kokoro-multi-lang-v1_0.tar.bz2"),
        VoiceModelDownload(title: "Piper Cori", detail: "English (UK). 116 MB.", file: "vits-piper-en_GB-cori-high.tar.bz2"),
        VoiceModelDownload(title: "Piper Thorsten", detail: "German. 116 MB.", file: "vits-piper-de_DE-thorsten-high.tar.bz2"),
    ]

    /// Every model of the project. A Piper voice from this page works; a model of another kind does not.
    static let allModelsPage = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/tag/tts-models")!
}

/// The reader's voice models: a folder each, in the app's own container.
@Observable
@MainActor
final class VoiceModelStore {
    static let shared = VoiceModelStore(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("PageFlow/Voices", isDirectory: true))

    enum AddError: LocalizedError {
        case notAModel
        case cannotUnpack

        var errorDescription: String? {
            switch self {
            case .notAModel:
                "This is not a voice model that PageFlow can use. Use the Kokoro model or a Piper voice from the list."
            case .cannotUnpack:
                "PageFlow could not open this file as a voice model. Choose the downloaded file that ends in .tar.bz2."
            }
        }
    }

    let directory: URL
    private(set) var models: [VoiceModel] = []
    /// A model is being copied in.
    private(set) var isAdding = false

    init(directory: URL) {
        self.directory = directory
        reload()
    }

    var voices: [VoiceModel.Voice] { models.flatMap(\.voices) }

    func voice(withIdentifier identifier: String?) -> (model: VoiceModel, voice: VoiceModel.Voice)? {
        guard let identifier, identifier.hasPrefix(VoiceModel.identifierPrefix) else { return nil }
        for model in models {
            if let voice = model.voices.first(where: { $0.id == identifier }) { return (model, voice) }
        }
        return nil
    }

    func reload() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        models = folders.compactMap(VoiceModel.init(directory:)).sorted { $0.id < $1.id }
    }

    /// Adds a model from a downloaded archive (`.tar.bz2`) or from a folder
    /// already unpacked. The copy is the app's own: the download can go.
    func add(from source: URL) async throws {
        isAdding = true
        defer { isAdding = false }
        let directory = directory
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try await Task.detached(priority: .userInitiated) {
            try Self.install(source, into: directory)
        }.value
        reload()
    }

    func remove(_ model: VoiceModel) {
        try? FileManager.default.removeItem(at: model.directory)
        reload()
    }

    /// The size of a model's folder, for Settings.
    nonisolated static func size(of model: VoiceModel) -> Int64 {
        let files = FileManager.default.enumerator(at: model.directory, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let file = files?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    // MARK: - Installing

    private nonisolated static func install(_ source: URL, into directory: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let work = fileManager.temporaryDirectory.appendingPathComponent("voice-model-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }

        var isFolder: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isFolder) else { throw AddError.notAModel }
        let unpacked: URL
        if isFolder.boolValue {
            unpacked = source
        } else {
            // The archive is copied into the container first, so `tar` needs
            // no access outside it.
            let archive = work.appendingPathComponent("archive")
            try fileManager.copyItem(at: source, to: archive)
            unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
            try fileManager.createDirectory(at: unpacked, withIntermediateDirectories: true)
            try unpack(archive, into: unpacked)
        }
        guard let found = modelFolder(in: unpacked) else { throw AddError.notAModel }
        let destination = directory.appendingPathComponent(found.lastPathComponent, isDirectory: true)
        let staged = work.appendingPathComponent("staged", isDirectory: true)
        // A folder the reader chose is copied; one unpacked here is moved.
        if isFolder.boolValue {
            try fileManager.copyItem(at: found, to: staged)
        } else {
            try fileManager.moveItem(at: found, to: staged)
        }
        if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
        try fileManager.moveItem(at: staged, to: destination)
    }

    /// The folder itself, or the one folder inside it, when it holds a model.
    private nonisolated static func modelFolder(in folder: URL) -> URL? {
        if VoiceModel(directory: folder) != nil { return folder }
        let inside = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return inside.first { VoiceModel(directory: $0) != nil }
    }

    /// macOS's own `tar`, which reads `.tar.bz2`, `.tar.gz` and `.zip`. It
    /// runs inside the app's sandbox and refuses paths that leave the folder.
    private nonisolated static func unpack(_ archive: URL, into folder: URL) throws {
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xf", archive.path, "-C", folder.path]
        tar.standardError = FileHandle.nullDevice
        tar.standardOutput = FileHandle.nullDevice
        do {
            try tar.run()
        } catch {
            throw AddError.cannotUnpack
        }
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else { throw AddError.cannotUnpack }
    }
}
