//
//  VoiceModelSpeech.swift
//  PageFlow
//
//  Read Aloud's voice: one of the Mac's own voices, or a voice model that
//  runs on this Mac (VoiceModels.swift). `ReadAloudSpeech` chooses between
//  the two for every sentence, so a change in Settings or a document in
//  another language takes effect at the next sentence.
//
//  The model is run by sherpa-onnx, which is linked only into the local
//  build that has it (LOCAL_VOICE_MODELS, see Vendor/sherpa-onnx/README.md).
//

import AVFoundation
import Foundation

/// The voice Read Aloud speaks with: the Mac's, or a voice model's.
final class ReadAloudSpeech: EPUBSpeechSynthesizing {
    var onEvent: ((EPUBSpeechEvent) -> Void)? {
        didSet {
            system.onEvent = onEvent
            #if LOCAL_VOICE_MODELS
            model.onEvent = onEvent
            #endif
        }
    }

    /// 0 is silent: the voice runs and reports its words without sound, for a test.
    var volume: Float = 1 {
        didSet {
            system.volume = volume
            #if LOCAL_VOICE_MODELS
            model.volume = volume
            #endif
        }
    }

    private let system = EPUBSystemSpeech()
    /// Whichever of the two was given the last sentence.
    private var sounding: (any EPUBSpeechEngine)?

    #if LOCAL_VOICE_MODELS
    private let model = VoiceModelSpeech()

    init() {
        // A model that cannot make the sound leaves the sentence to the Mac's voice.
        model.onFailure = { [weak self] text, language in
            guard let self else { return }
            self.sounding = self.system
            self.system.speak(text, language: language)
        }
    }
    #endif

    func speak(_ text: String, language: String?) {
        #if LOCAL_VOICE_MODELS
        if let choice = ReadAloudVoice.modelVoice(for: language) {
            system.stop()
            sounding = model
            model.speak(text, language: language, voice: choice.voice, in: choice.model)
            return
        }
        model.stop()
        #endif
        sounding = system
        system.speak(text, language: language)
    }

    func prepare(_ text: String, language: String?) {
        #if LOCAL_VOICE_MODELS
        if let choice = ReadAloudVoice.modelVoice(for: language) {
            model.prepare(text, voice: choice.voice, in: choice.model)
        }
        #endif
    }

    func pause() { sounding?.pause() }
    func resume() { sounding?.resume() }

    func stop() {
        system.stop()
        #if LOCAL_VOICE_MODELS
        model.stop()
        #endif
    }
}

#if LOCAL_VOICE_MODELS
import CSherpaOnnx

/// Makes sound from text with a voice model. One model is loaded at a time,
/// and it is let go when nothing was read for a while. Every call runs on one
/// queue: the library's object is not made for two callers at once.
nonisolated final class VoiceModelEngine: @unchecked Sendable {
    static let shared = VoiceModelEngine()

    struct Audio: Sendable {
        let samples: [Float]
        let sampleRate: Int

        var duration: TimeInterval { sampleRate > 0 ? Double(samples.count) / Double(sampleRate) : 0 }
    }

    /// A loaded model takes several hundred megabytes; it goes after this long without use.
    private static let idleSeconds = 180.0

    private let queue = DispatchQueue(label: "com.pageflow.voice-model", qos: .userInitiated)
    // Only on `queue`.
    private var loaded: (key: String, tts: OpaquePointer)?
    private var uses = 0

    /// The performance cores, eight at most. More threads than that slow the model down.
    private static let threads: Int32 = {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0) != 0 || count <= 0 {
            count = Int32(ProcessInfo.processInfo.activeProcessorCount / 2)
        }
        return min(max(count, 2), 8)
    }()

    /// A sentence being made. Its place in the queue is taken when it is
    /// created, so sentences are made in the order they were asked for.
    final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private var isDone = false
        private var result: Audio?
        private var cancelled = false
        private var waiting: [CheckedContinuation<Audio?, Never>] = []

        /// A job not yet started is skipped. One that runs is finished: the library cannot stop midway.
        func cancel() {
            lock.withLock { cancelled = true }
        }

        fileprivate var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        fileprivate func finish(_ audio: Audio?) {
            let waiting = lock.withLock {
                isDone = true
                result = audio
                defer { self.waiting = [] }
                return self.waiting
            }
            waiting.forEach { $0.resume(returning: audio) }
        }

        /// The sound, or nil when the model could not make it or the job was cancelled.
        func audio() async -> Audio? {
            await withCheckedContinuation { continuation in
                let done: Bool = lock.withLock {
                    if !isDone { waiting.append(continuation) }
                    return isDone
                }
                if done { continuation.resume(returning: lock.withLock { result }) }
            }
        }
    }

    /// `speed` is how many times the voice's own pace: the model itself
    /// speaks faster or slower, so the pitch stays the voice's.
    func start(_ text: String, voice: VoiceModel.Voice, in model: VoiceModel, speed: Double = 1) -> Job {
        let job = Job()
        queue.async {
            job.finish(job.isCancelled ? nil : self.generateOnQueue(text, voice: voice, in: model, speed: speed))
        }
        return job
    }

    func generate(_ text: String, voice: VoiceModel.Voice, in model: VoiceModel, speed: Double = 1) async -> Audio? {
        await start(text, voice: voice, in: model, speed: speed).audio()
    }

    private func generateOnQueue(_ text: String, voice: VoiceModel.Voice, in model: VoiceModel, speed: Double) -> Audio? {
        uses += 1
        let use = uses
        queue.asyncAfter(deadline: .now() + Self.idleSeconds) { [weak self] in
            guard let self, self.uses == use else { return }
            self.unloadOnQueue()
        }
        guard let tts = load(model, for: voice),
              let audio = SherpaOnnxOfflineTtsGenerate(tts, text, Int32(voice.speaker), Float(speed)) else { return nil }
        defer { SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio) }
        let count = Int(audio.pointee.n)
        guard count > 0, let samples = audio.pointee.samples else { return nil }
        return Audio(samples: Array(UnsafeBufferPointer(start: samples, count: count)), sampleRate: Int(audio.pointee.sample_rate))
    }

    private func unloadOnQueue() {
        if let loaded { SherpaOnnxDestroyOfflineTts(loaded.tts) }
        loaded = nil
    }

    /// The model, set up for the voice's language. A Kokoro voice of another
    /// language needs the model loaded again with that language's word list.
    private func load(_ model: VoiceModel, for voice: VoiceModel.Voice) -> OpaquePointer? {
        func path(_ name: String) -> String { model.directory.appendingPathComponent(name).path }
        let kokoro = model.kokoroText(for: voice)
        let key = "\(model.directory.path)|\(model.kind == .kokoro ? kokoro.lexicons.joined(separator: ",") + "|" + kokoro.language : "")"
        if let loaded, loaded.key == key { return loaded.tts }
        unloadOnQueue()

        // The library copies every string while it loads the model.
        var strings: [UnsafeMutablePointer<CChar>] = []
        defer { strings.forEach { free($0) } }
        func c(_ string: String) -> UnsafePointer<CChar>? {
            guard let copy = strdup(string) else { return nil }
            strings.append(copy)
            return UnsafePointer(copy)
        }

        var config = SherpaOnnxOfflineTtsConfig()
        switch model.kind {
        case .kokoro:
            config.model.kokoro.model = c(path(model.modelFile))
            config.model.kokoro.voices = c(path("voices.bin"))
            config.model.kokoro.tokens = c(path("tokens.txt"))
            config.model.kokoro.data_dir = c(path("espeak-ng-data"))
            config.model.kokoro.length_scale = 1
            let lexicons = kokoro.lexicons.map(path).filter { FileManager.default.fileExists(atPath: $0) }
            if !lexicons.isEmpty { config.model.kokoro.lexicon = c(lexicons.joined(separator: ",")) }
            if !kokoro.language.isEmpty { config.model.kokoro.lang = c(kokoro.language) }
        case .piper:
            config.model.vits.model = c(path(model.modelFile))
            config.model.vits.tokens = c(path("tokens.txt"))
            config.model.vits.data_dir = c(path("espeak-ng-data"))
            // The library's own defaults for a VITS model.
            config.model.vits.noise_scale = 0.667
            config.model.vits.noise_scale_w = 0.8
            config.model.vits.length_scale = 1
        }
        config.model.num_threads = Self.threads
        config.model.provider = c("cpu")
        config.max_num_sentences = 1
        config.silence_scale = 0.2

        guard let tts = SherpaOnnxCreateOfflineTts(&config) else { return nil }
        loaded = (key, tts)
        return tts
    }
}

/// Plays a voice model's sentences. The model needs a moment for each one,
/// so the next sentence is made while this one plays (`prepare`).
final class VoiceModelSpeech: NSObject, EPUBSpeechEngine, AVAudioPlayerDelegate {
    var onEvent: ((EPUBSpeechEvent) -> Void)?
    /// The sentence could not be made or played: (text, language).
    var onFailure: ((String, String?) -> Void)?
    var volume: Float = 1 {
        didSet { player?.volume = volume }
    }

    private var player: AVAudioPlayer?
    /// Bumps with every sentence and stop; work for an older one is dropped.
    private var token = 0
    private var isPaused = false
    /// Sentences being made or made, by voice and text.
    private var made: [String: VoiceModelEngine.Job] = [:]

    // The model gives sound without word times. The word painted is the one
    // at the same share of the text as the sound is of its length.
    private var words: [NSRange] = []
    private var textLength = 0
    private var lastWord: NSRange?
    private var wordTimer: Timer?
    private var lastTime: TimeInterval = -1
    private var stalledTicks = 0
    /// Less sound than this left at a resume: the sentence is over.
    private static let endMargin: TimeInterval = 0.1
    /// Timer ticks (of 0.05 s) with a standing clock before the sentence is taken as over.
    private static let stallTicks = 10

    /// Held while a sentence is made or played. Without it macOS slows the
    /// app down when its window is behind another one (App Nap), and the
    /// model then takes several times longer.
    private var activity: NSObjectProtocol?

    private func setActive(_ active: Bool) {
        if active, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Read Aloud")
        } else if !active, let held = activity {
            ProcessInfo.processInfo.endActivity(held)
            activity = nil
        }
    }

    /// A sentence made at one speed is not the sentence at another.
    private func key(_ text: String, _ voice: VoiceModel.Voice) -> String {
        "\(voice.id)\n\(SettingsManager.shared.readAloudSpeed)\n\(text)"
    }

    private func job(_ text: String, voice: VoiceModel.Voice, in model: VoiceModel) -> VoiceModelEngine.Job {
        let key = key(text, voice)
        if let job = made[key] { return job }
        let job = VoiceModelEngine.shared.start(text, voice: voice, in: model, speed: SettingsManager.shared.readAloudSpeed)
        made[key] = job
        return job
    }

    /// Starts making a sentence that `speak` will soon ask for.
    func prepare(_ text: String, voice: VoiceModel.Voice, in model: VoiceModel) {
        _ = job(text, voice: voice, in: model)
    }

    /// Lets go of the sentences made ahead, but for `keep`. One not yet started is never made.
    private func forget(keeping keep: String? = nil) {
        for (key, job) in made where key != keep { job.cancel() }
        made = made.filter { $0.key == keep }
    }

    func speak(_ text: String, language: String?, voice: VoiceModel.Voice, in model: VoiceModel) {
        stopPlayer()
        setActive(true)
        // A new sentence is always to be spoken now. A pause made between two
        // sentences, with nothing playing, must not hold this one back.
        isPaused = false
        token += 1
        let mine = token
        let key = key(text, voice)
        let making = job(text, voice: voice, in: model)
        // Only this sentence is kept, and then the one `prepare` adds after it.
        forget(keeping: key)
        Task { [weak self] in
            let audio = await making.audio()
            guard let self, mine == self.token else { return }
            self.made[key] = nil
            guard let audio, let player = try? AVAudioPlayer(data: Self.wave(audio)) else {
                self.onFailure?(text, language)
                return
            }
            player.delegate = self
            player.volume = self.volume
            self.player = player
            self.words = Self.words(in: text)
            self.textLength = (text as NSString).length
            self.lastWord = nil
            if !self.isPaused { self.play() }
        }
    }

    func pause() {
        isPaused = true
        player?.pause()
        wordTimer?.invalidate()
        setActive(false)
    }

    func resume() {
        isPaused = false
        setActive(true)
        guard let player else { return }
        // `AVAudioPlayer`, paused in the last moment of a sound, plays on
        // without ever reporting the end. So little is left that the
        // sentence counts as spoken.
        if player.duration - player.currentTime < Self.endMargin {
            finishSentence()
        } else {
            // Also a sentence that arrived during the pause starts now.
            play()
        }
    }

    /// The sentence is over: the player's own report, or ours in its place.
    private func finishSentence() {
        stopPlayer()
        onEvent?(.finished)
    }

    func stop() {
        token += 1
        isPaused = false
        forget()
        stopPlayer()
        setActive(false)
    }

    private func stopPlayer() {
        wordTimer?.invalidate()
        wordTimer = nil
        lastTime = -1
        stalledTicks = 0
        player?.delegate = nil
        player?.stop()
        player = nil
    }

    private func play() {
        guard let player else { return }
        player.play()
        wordTimer?.invalidate()
        wordTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportWord() }
        }
    }

    private func reportWord() {
        guard let player else { return }
        // The same fault from the other side: the player says it plays, and its clock stands still.
        if player.isPlaying, player.currentTime == lastTime {
            stalledTicks += 1
            if stalledTicks >= Self.stallTicks { return finishSentence() }
        } else {
            stalledTicks = 0
            lastTime = player.currentTime
        }
        guard player.isPlaying, player.duration > 0, textLength > 0 else { return }
        let place = Int(player.currentTime / player.duration * Double(textLength))
        guard let word = words.first(where: { NSMaxRange($0) > place }), word != lastWord else { return }
        lastWord = word
        onEvent?(.willSpeak(word))
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard player === self.player else { return }
                self.finishSentence()
            }
        }
    }

    private static func words(in text: String) -> [NSRange] {
        var words: [NSRange] = []
        let string = text as NSString
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length),
                                   options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            words.append(range)
        }
        return words
    }

    /// The samples as a 16-bit WAV file in memory, which `AVAudioPlayer` plays.
    private static func wave(_ audio: VoiceModelEngine.Audio) -> Data {
        let bytes = audio.samples.count * 2
        var data = Data(capacity: 44 + bytes)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + bytes))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))                              // size of the format block
        append(UInt16(1))                               // PCM
        append(UInt16(1))                               // one channel
        append(UInt32(audio.sampleRate))
        append(UInt32(audio.sampleRate * 2))            // bytes each second
        append(UInt16(2))                               // bytes each sample
        append(UInt16(16))                              // bits each sample
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(bytes))
        // This Mac's byte order is the file's (little-endian).
        let pcm = audio.samples.map { Int16(max(-1, min(1, $0)) * 32767) }
        pcm.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
        return data
    }
}
#endif
