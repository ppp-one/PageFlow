//
//  EPUBReadAloud.swift
//  PageFlow
//
//  Read Aloud: the book's own recording (EPUBNarration) where a chapter has
//  one, else the Mac's own voice a sentence at a time, from the selection or
//  the top of the page, offline, while the pages paint the sentence and the
//  word being spoken and turn (or scroll) to keep them in view. Only the
//  recording's speed is saved.
//

import AppKit
import AVFoundation
import NaturalLanguage

/// What a speech engine reports about the text it was given, in that text's
/// own UTF-16 offsets.
enum EPUBSpeechEvent: Equatable {
    case willSpeak(NSRange)
    case finished
    /// What it was given can't be sounded.
    case failed
}

/// What Read Aloud needs of whatever is sounding, voice or recording.
@MainActor
protocol EPUBSpeechEngine: AnyObject {
    /// Events for what the engine was last given, on the main actor.
    var onEvent: ((EPUBSpeechEvent) -> Void)? { get set }
    func pause()
    func resume()
    func stop()
}

/// A speech engine: the system's, or a fake in tests.
@MainActor
protocol EPUBSpeechSynthesizing: EPUBSpeechEngine {
    func speak(_ text: String, language: String?)
    /// The sentence `speak` gets next. A voice that needs time to make its
    /// sound (a voice model) starts on it now.
    func prepare(_ text: String, language: String?)
}

extension EPUBSpeechSynthesizing {
    func prepare(_ text: String, language: String?) {}
}

/// The words Read Aloud is on, in chapter offsets: the sentence, and the
/// word in it once the voice reaches one.
struct EPUBSpokenRange: Equatable {
    var chapter: Int
    var sentence: NSRange
    var word: NSRange?

    /// Where the voice is now: the word, else the sentence's start.
    var location: Int { (word ?? sentence).location }
}

@Observable
@MainActor
final class EPUBReadAloud {
    enum State: Equatable { case idle, speaking, paused }

    private(set) var state = State.idle
    var isActive: Bool { state != .idle }
    /// What pages paint. Not observed: pages repaint on
    /// `epubPageMarksDidChange`, so speech never re-renders the tab.
    @ObservationIgnored private(set) var spoken: EPUBSpokenRange?
    /// Bumps with every start and stop; a surface's own following resets with it.
    @ObservationIgnored private(set) var session = 0
    /// Bumps when the book is laid out anew, which moves the view by itself.
    @ObservationIgnored private(set) var layoutMoves = 0

    /// Made at the first start, so a book never read aloud has no engine.
    @ObservationIgnored var makeSynthesizer: () -> any EPUBSpeechSynthesizing = { ReadAloudSpeech() }
    /// Made at the first recorded clip, so only a narrated book has one.
    @ObservationIgnored var makeNarrator: () -> any EPUBNarrationPlaying = {
        EPUBNarrationPlayer { _, _ in throw CocoaError(.fileNoSuchFile) }
    }
    /// A chapter's recording placed on its text; empty when it has none.
    @ObservationIgnored var chapterClips: (Int) async -> [EPUBNarrationClip] = { _ in [] }
    /// A chapter's text, styled on demand; nil past the book's end.
    @ObservationIgnored var chapterText: (Int) async -> String? = { _ in nil }
    @ObservationIgnored var chapterCount: () -> Int = { 0 }
    /// A chapter the voice passes over: a supplement, outside the reading flow.
    @ObservationIgnored var skipsChapter: (Int) -> Bool = { _ in false }
    /// Where Start Speaking begins: the selection, else the page's top.
    @ObservationIgnored var startPosition: () -> EPUBTextPosition? = { nil }
    /// Where Start Speaking stops: the selection's end, else the book's.
    @ObservationIgnored var stopPosition: () -> EPUBTextPosition? = { nil }
    /// Called as the voice moves, to keep its words on screen.
    @ObservationIgnored var onSpokenMove: (EPUBSpokenRange) -> Void = { _ in }
    /// Whether the book's pages keep the voice in view (the book's, not a surface's).
    @ObservationIgnored var pageFollow = EPUBReadAloudFollow()
    /// Silence after a spoken sentence, in seconds (Settings). Not after a recorded clip.
    @ObservationIgnored var sentencePause: () -> TimeInterval = { SettingsManager.shared.readAloudSentencePause }

    /// The book carries its own narration, so the controls say so.
    /// The chapters with a recording of their own.
    var narratedChapters: Set<Int> = []
    var hasNarration: Bool { !narratedChapters.isEmpty }
    /// How long the narration runs, when the package says.
    var narrationDuration: TimeInterval?
    /// How fast recordings play.
    var narrationRate: Float = 1 {
        didSet { narrator?.rate = narrationRate }
    }

    /// The controls follow changes of playback engine, independently of per-word updates.
    private var activeNarration = false

    /// What the controls call reading aloud in this book.
    var startTitle: String { usesNarration ? "Play Narration" : "Start Speaking" }
    var stopTitle: String { usesNarration ? "Stop Narration" : "Stop Speaking" }
    var pauseTitle: String { usesNarration ? "Pause Narration" : "Pause Speaking" }
    var resumeTitle: String { usesNarration ? "Resume Narration" : "Resume Speaking" }
    /// Whether the recording is what plays, or would play from here: a book
    /// can be narrated only in part, and the voice reads the rest.
    var usesNarration: Bool {
        if isActive { return activeNarration }
        guard let start = startPosition() else { return hasNarration }
        return narratedChapters.contains(start.chapter)
    }
    /// What the book's narration is, for help tags: its length when known.
    var startHelp: String {
        guard usesNarration else { return "Read aloud from the selection or the top of the page" }
        let length = narrationDuration.flatMap { Self.durationFormatter.string(from: $0) }.map { " (\($0))" } ?? ""
        return "Play the book's own narration from the selection or the top of the page\(length)"
    }
    /// What Stop, Pause and Resume act on, for help tags.
    var helpNoun: String { usesNarration ? "the narration" : "reading aloud" }

    static let narrationRates: [Float] = [0.75, 1, 1.25, 1.5, 2]

    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = .short
        return formatter
    }()

    @ObservationIgnored private var synthesizer: (any EPUBSpeechSynthesizing)?
    @ObservationIgnored private var narrator: (any EPUBNarrationPlaying)?
    /// Whichever of the two sounded last.
    @ObservationIgnored private var sounding: (any EPUBSpeechEngine)?
    @ObservationIgnored private var loaded: SpokenChapter?
    /// The language of the last chapter whose language was plain. A chapter
    /// with too few words to tell (a page of figure labels) is read in it.
    @ObservationIgnored private var lastLanguage: String?
    @ObservationIgnored private var limit: EPUBTextPosition?
    /// The next sentence, reached while paused: spoken on Resume.
    @ObservationIgnored private var held: EPUBTextPosition?
    /// The next recorded clip, reached while paused: played on Resume.
    @ObservationIgnored private var heldClip: (index: Int, offset: Int)?
    /// The clip being played and where speech should take over if it fails.
    @ObservationIgnored private var playing: (index: Int, offset: Int)?
    /// Audio files this reading found it can't play.
    @ObservationIgnored private var unplayable: Set<String> = []

    /// Starts where Start Speaking begins.
    func start() {
        guard let position = startPosition() else { return }
        start(at: position, until: stopPosition())
    }

    func start(at position: EPUBTextPosition, until limit: EPUBTextPosition? = nil) {
        stop()
        self.limit = limit
        activeNarration = narratedChapters.contains(position.chapter)
        state = .speaking
        pageFollow = EPUBReadAloudFollow()
        let session = session
        Task { await speakSentence(from: position, session: session) }
    }

    func toggle() {
        if isActive { stop() } else { start() }
    }

    func togglePause() {
        switch state {
        case .speaking:
            state = .paused
            sounding?.pause()
        case .paused:
            state = .speaking
            if let heldClip {
                self.heldClip = nil
                playClip(heldClip.index, from: heldClip.offset)
            } else if let held {
                self.held = nil
                let session = session
                Task { await speakSentence(from: held, session: session) }
            } else {
                sounding?.resume()
            }
        case .idle:
            break
        }
    }

    func stop() {
        session &+= 1
        synthesizer?.stop()
        narrator?.stop()
        loaded = nil
        lastLanguage = nil
        limit = nil
        held = nil
        heldClip = nil
        playing = nil
        unplayable = []
        guard state != .idle || spoken != nil else { return }
        state = .idle
        setSpoken(nil)
    }

    // MARK: - Speaking

    /// Speaks the next sentence at or after `position`, moving on to the
    /// next chapter at a chapter's end and stopping at the book's or the limit.
    /// While paused it only marks the sentence, for Resume to speak.
    private func speakSentence(from position: EPUBTextPosition, session: Int) async {
        var position = position
        while session == self.session {
            guard position.chapter < chapterCount() else { break }
            if skipsChapter(position.chapter) {
                position = EPUBTextPosition(chapter: position.chapter + 1, offset: 0)
                continue
            }
            guard let chapter = await load(position.chapter, session: session), session == self.session else { break }
            // A recording that can't play at all leaves its chapter to the voice.
            let isNarrated = chapter.clips.contains { !unplayable.contains($0.audio) }
            if isNarrated, let clip = chapter.clips.firstIndex(where: {
                NSMaxRange($0.range) > position.offset && !unplayable.contains($0.audio)
            }) {
                playClip(clip, from: position.offset)
                return
            }
            if !isNarrated, var sentence = Self.sentence(in: chapter.text, from: position.offset) {
                activeNarration = false
                if let limit, limit.chapter == position.chapter {
                    guard sentence.location < limit.offset else { break }
                    sentence.length = min(sentence.length, limit.offset - sentence.location)
                }
                if state == .paused {
                    held = EPUBTextPosition(chapter: position.chapter, offset: sentence.location)
                    setSpoken(EPUBSpokenRange(chapter: position.chapter, sentence: sentence))
                    return
                }
                let synthesizer = synthesizer ?? makeSynthesizer()
                if self.synthesizer == nil {
                    self.synthesizer = synthesizer
                    synthesizer.onEvent = { [weak self] in self?.handle($0) }
                }
                setSpoken(EPUBSpokenRange(chapter: position.chapter, sentence: sentence))
                playing = nil
                sounding = synthesizer
                synthesizer.speak(Self.speech(chapter.text.substring(with: sentence)), language: chapter.language)
                // The sentence after this one, cut at the same limit, so the words match what `speak` gets then.
                if var next = Self.sentence(in: chapter.text, from: NSMaxRange(sentence)) {
                    if let limit, limit.chapter == position.chapter {
                        next.length = max(0, min(next.length, limit.offset - next.location))
                    }
                    if next.length > 0 {
                        synthesizer.prepare(Self.speech(chapter.text.substring(with: next)), language: chapter.language)
                    }
                }
                return
            }
            position = EPUBTextPosition(chapter: position.chapter + 1, offset: 0)
            if let limit, position.chapter > limit.chapter { break }
        }
        if session == self.session { stop() }
    }

    /// Plays the first playable clip from `index` of the loaded chapter, or
    /// moves on to the next chapter. `offset` is where the text starts being
    /// read: a clip begun midway plays from about there, in proportion, and
    /// paints from there. One with no known end plays and paints from its start.
    /// A clip's sound is never cut, even past a selection's end.
    private func playClip(_ index: Int, from offset: Int = 0) {
        guard let chapter = loaded, index <= chapter.clips.count else { return stop() }
        guard let next = chapter.clips[index...].firstIndex(where: { !unplayable.contains($0.audio) }) else {
            let following = EPUBTextPosition(chapter: chapter.chapter + 1, offset: 0)
            if let limit, following.chapter > limit.chapter { return stop() }
            let session = session
            Task { await speakSentence(from: following, session: session) }
            return
        }
        var clip = chapter.clips[next]
        let requestedStart = max(clip.range.location, offset)
        let start = clip.end == nil ? clip.range.location : requestedStart
        if start > clip.range.location, let end = clip.end {
            clip.begin += (end - clip.begin) * Double(start - clip.range.location) / Double(clip.range.length)
        }
        var range = NSRange(location: start, length: NSMaxRange(clip.range) - start)
        if let limit, limit.chapter == chapter.chapter {
            guard range.location < limit.offset else { return stop() }
            range.length = min(range.length, limit.offset - range.location)
        }
        activeNarration = true
        setSpoken(EPUBSpokenRange(chapter: chapter.chapter, sentence: range))
        guard state != .paused else {
            heldClip = (next, requestedStart)
            return
        }
        let narrator = narrator ?? makeNarrator()
        if self.narrator == nil {
            self.narrator = narrator
            narrator.rate = narrationRate
            narrator.onEvent = { [weak self] in self?.handle($0) }
        }
        playing = (next, requestedStart)
        sounding = narrator
        narrator.play(clip)
    }

    /// A clip's audio file can't play: on to the next clip that can, or back
    /// to the voice when none of this chapter's can.
    private func clipFailed(_ index: Int, from offset: Int) {
        guard let chapter = loaded, chapter.clips.indices.contains(index) else { return stop() }
        let clip = chapter.clips[index]
        unplayable.insert(clip.audio)
        playing = nil
        if chapter.clips.contains(where: { !unplayable.contains($0.audio) }) {
            playClip(index + 1)
        } else {
            let position = EPUBTextPosition(chapter: chapter.chapter, offset: offset)
            let session = session
            Task { await speakSentence(from: position, session: session) }
        }
    }

    private struct SpokenChapter {
        let chapter: Int
        let text: NSString
        let language: String?
        let clips: [EPUBNarrationClip]
    }

    private func load(_ chapter: Int, session: Int) async -> SpokenChapter? {
        if let loaded, loaded.chapter == chapter { return loaded }
        guard let string = await chapterText(chapter) else { return nil }
        let clips = await chapterClips(chapter)
        let text = string as NSString
        // A stopped session's late load must not replace the current chapter.
        guard session == self.session else { return nil }
        let language = Self.language(of: text) ?? lastLanguage
        lastLanguage = language
        let loaded = SpokenChapter(chapter: chapter, text: text, language: language, clips: clips)
        self.loaded = loaded
        return loaded
    }

    private func handle(_ event: EPUBSpeechEvent) {
        guard isActive, var spoken else { return }
        switch event {
        case .willSpeak(let local):
            guard local.location != NSNotFound, NSMaxRange(local) <= spoken.sentence.length else { return }
            spoken.word = NSRange(location: spoken.sentence.location + local.location, length: local.length)
            setSpoken(spoken)
        case .failed:
            if let playing { clipFailed(playing.index, from: playing.offset) }
        case .finished:
            // In step, so the next clip of a file runs on without a gap.
            if let playing { return playClip(playing.index + 1) }
            let next = EPUBTextPosition(chapter: spoken.chapter, offset: NSMaxRange(spoken.sentence))
            let session = session
            let pause = sentencePause()
            Task {
                if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
                await speakSentence(from: next, session: session)
            }
        }
    }

    private func setSpoken(_ new: EPUBSpokenRange?) {
        spoken = new
        NotificationCenter.default.post(name: .epubPageMarksDidChange, object: self)
        if let new { onSpokenMove(new) }
    }

    // MARK: - Text

    /// A sentence at most this long; longer runs (a table, a list without
    /// stops) are read in pieces.
    static let maxSentenceLength = 600

    /// The next sentence from `offset`: past blanks, line breaks and images,
    /// ending at its paragraph's end at the latest, without the blanks at
    /// its end. Nil past the text's last words.
    static func sentence(in text: NSString, from offset: Int) -> NSRange? {
        func isBlank(_ index: Int) -> Bool {
            let character = text.character(at: index)
            return character == 0xFFFC || (Unicode.Scalar(character).map(CharacterSet.whitespacesAndNewlines.contains) ?? false)
        }
        var start = max(0, offset)
        while start < text.length, isBlank(start) { start += 1 }
        guard start < text.length else { return nil }
        let paragraph = text.paragraphRange(for: NSRange(location: start, length: 0))
        let rest = NSRange(location: start, length: NSMaxRange(paragraph) - start)
        var sentence = rest
        text.enumerateSubstrings(in: rest, options: [.bySentences, .substringNotRequired]) { _, range, _, stop in
            sentence = range
            // "Dr." is not a sentence: the next one belongs to it.
            if !endsWithAbbreviation(text, range) { stop.pointee = true }
        }
        sentence = NSRange(location: start, length: NSMaxRange(sentence) - start)
        if sentence.length > maxSentenceLength {
            // At the last space inside the limit, else at the limit.
            let window = NSRange(location: start, length: maxSentenceLength)
            let space = text.rangeOfCharacter(from: .whitespaces, options: .backwards, range: window)
            let end = space.location != NSNotFound && space.location > start ? space.location : NSMaxRange(window)
            sentence.length = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start)).length
        }
        while sentence.length > 0, isBlank(NSMaxRange(sentence) - 1) { sentence.length -= 1 }
        return sentence.length > 0 ? sentence : nil
    }

    /// Words with a full stop that do not end a sentence, where the next
    /// word often has a capital letter and looks like a new sentence.
    private static let abbreviations: Set<String> = [
        "Dr", "Mr", "Mrs", "Ms", "Prof", "St", "Sr", "Jr", "Mt", "Fig", "Figs", "Eq", "Eqs", "No", "Nos", "Vol",
        "Ch", "Sec", "pp", "vs", "cf", "Inc", "Ltd", "Co", "e.g", "i.e",
    ]

    /// Whether a sentence the system found ends in an abbreviation or a
    /// single initial ("J. Smith"), so it runs on.
    static func endsWithAbbreviation(_ text: NSString, _ range: NSRange) -> Bool {
        let sentence = text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
        guard sentence.hasSuffix(".") else { return false }
        let word = sentence.dropLast().split(whereSeparator: { $0.isWhitespace || $0 == "(" }).last.map(String.init) ?? ""
        if word.count == 1, word.first?.isUppercase == true { return true }
        return abbreviations.contains(word)
    }

    /// The words the voice gets: images become spaces, so its word offsets
    /// stay the chapter's.
    static func speech(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{FFFC}", with: " ")
    }

    /// How much of a chapter is looked at for its language.
    private static let languageSampleLength = 2_000
    /// A language the system is less sure of than this is not taken.
    static let languageConfidence = 0.5
    /// A line with this many words counts as prose.
    private static let proseWords = 6

    /// The chapter's main language, or nil when its words do not tell.
    ///
    /// Figure labels, table cells and a list of references look like any
    /// language to the system: a page of an English paper that opens with a
    /// figure's labels came out as Swedish. So the chapter's opening is
    /// judged twice, as it is and its prose alone (the lines with several
    /// words), and the surer answer counts, when it is sure enough. A nil
    /// leaves the voice as it was (`lastLanguage`, the reader's choice).
    static func language(of text: NSString) -> String? {
        let opening = text.substring(with: NSRange(location: 0, length: min(text.length, languageSampleLength)))
        var prose = ""
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byLines) { line, _, _, stop in
            guard let line, line.split(whereSeparator: \.isWhitespace).count >= proseWords else { return }
            prose += line + "\n"
            if prose.utf16.count >= languageSampleLength { stop.pointee = true }
        }
        func guess(_ sample: String) -> (language: String, confidence: Double)? {
            guard !sample.isEmpty else { return nil }
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(sample)
            return recognizer.languageHypotheses(withMaximum: 1).first.map { ($0.key.rawValue, $0.value) }
        }
        guard let best = [guess(opening), guess(prose)].compactMap({ $0 }).max(by: { $0.confidence < $1.confidence }),
              best.confidence >= languageConfidence else { return nil }
        return best.language
    }

    // MARK: - Following

    /// The book was laid out anew: where the view lands isn't the reader's move.
    func viewRelaidOut() { layoutMoves &+= 1 }

    /// The pages that count as showing the voice: the ones on screen; in the
    /// continuous layouts, the rows around them, where the stack scrolls the
    /// line into view itself.
    static func pagesInView(currentPage: Int, pagesPerRow: Int, isContinuous: Bool) -> Range<Int> {
        isContinuous
            ? max(0, currentPage - pagesPerRow)..<(currentPage + pagesPerRow * 2)
            : currentPage..<(currentPage + pagesPerRow)
    }

    /// Where a continuous stack scrolls (its new top) to keep the spoken line
    /// in view: nil while the line is inside the window below the chrome,
    /// else the line placed a third of the way down.
    static func scrollTop(keeping line: CGRect, visible: CGRect, topInset: CGFloat) -> CGFloat? {
        let top = visible.minY + topInset
        let margin = min(line.height * 2, (visible.height - topInset) / 4)
        guard line.minY < top || line.maxY > visible.maxY - margin else { return nil }
        return line.minY - topInset - (visible.height - topInset) / 3
    }

    /// Where a stack scrolls sideways to keep the spoken words in view when
    /// zoomed: a vertical page's columns leave to the side. Nil while they're
    /// in view, or for a line wider than the window, which can't be.
    static func scrollLeft(keeping line: CGRect, visible: CGRect) -> CGFloat? {
        guard line.width < visible.width, line.minX < visible.minX || line.maxX > visible.maxX else { return nil }
        return line.midX - visible.width / 2
    }
}

/// Whether Read Aloud keeps its words on screen. It does from the start
/// and whenever they are in view; once the reader moves the view away from
/// them (a turn, a scroll, a jump), it leaves the reader there until the
/// words are back in view.
struct EPUBReadAloudFollow {
    private var following = true
    private var lastPlace: Int?

    /// Returns whether to bring the words into view. `place` is what the
    /// view shows (its page, its scroll offset); `inView` whether the
    /// words are in it.
    mutating func shouldFollow(inView: Bool, at place: Int) -> Bool {
        defer { lastPlace = place }
        if inView {
            following = true
            return false
        }
        if let lastPlace, lastPlace != place { following = false }
        return following
    }

    /// The view moved to `place` to follow the words.
    mutating func followed(to place: Int) {
        lastPlace = place
    }
}

/// The Mac's own voice. Which one: `ReadAloudVoice`.
final class EPUBSystemSpeech: NSObject, EPUBSpeechSynthesizing, AVSpeechSynthesizerDelegate {
    var onEvent: ((EPUBSpeechEvent) -> Void)?
    /// 0 is silent: the voice runs and reports its words without sound, for a test.
    var volume: Float = 1
    private let synthesizer = AVSpeechSynthesizer()
    /// Held so a finished utterance's address is never reused by the next.
    private var current: AVSpeechUtterance?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, language: String?) {
        let utterance = AVSpeechUtterance(string: text)
        let speed = SettingsManager.shared.readAloudSpeed
        if let voice = ReadAloudVoice.voice(for: language) {
            utterance.voice = voice
        } else if speed == 1 {
            // macOS's own choice of voice, at the reader's own Spoken Content rate.
            utterance.prefersAssistiveTechnologySettings = true
        }
        if speed != 1 { utterance.rate = ReadAloudVoice.macRate(forSpeed: speed) }
        utterance.volume = volume
        current = utterance
        synthesizer.speak(utterance)
    }

    func pause() { synthesizer.pauseSpeaking(at: .word) }
    func resume() { synthesizer.continueSpeaking() }

    func stop() {
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange,
                                       utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        DispatchQueue.main.async { MainActor.assumeIsolated { self.deliver(.willSpeak(range), for: id) } }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        DispatchQueue.main.async { MainActor.assumeIsolated { self.deliver(.finished, for: id) } }
    }

    /// Only the utterance being read reports; one stopped reports nothing.
    private func deliver(_ event: EPUBSpeechEvent, for utterance: ObjectIdentifier) {
        guard let current, utterance == ObjectIdentifier(current) else { return }
        onEvent?(event)
    }
}

/// Which voice Read Aloud uses.
///
/// The reader's choice in Settings, when it speaks the text's language.
/// Otherwise a voice model the reader added, when one speaks that language
/// (`modelVoice`). Otherwise the best of the Mac's voices installed for it:
/// Premium before Enhanced before the basic ones. Among equals, the Mac's
/// system voice, then the reader's own region (British before American for
/// en-GB).
///
/// A Siri voice is never among them. macOS keeps Siri voices to itself and
/// tells an app that the system voice is a basic one.
enum ReadAloudVoice {
    /// The voices a reader can choose: real ones, no novelty voices (Bells, Bad News).
    static var installed: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
    }

    /// The Mac's system voice, as an app is told it.
    static var systemVoiceIdentifier: String? { NSSpeechSynthesizer.defaultVoice.rawValue }

    static func base(_ code: String) -> String {
        String(code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "").lowercased()
    }

    /// The voice for text in `language`, or nil to leave the choice to macOS.
    static func voice(for language: String?) -> AVSpeechSynthesisVoice? {
        voice(for: language, chosen: SettingsManager.shared.readAloudVoiceIdentifier, system: systemVoiceIdentifier,
              preferredLanguages: Locale.preferredLanguages, installed: installed)
    }

    static func voice(for language: String?, chosen: String?, system: String?, preferredLanguages: [String],
                      installed: [AVSpeechSynthesisVoice]) -> AVSpeechSynthesisVoice? {
        // No language to go by: the reader's voice, whatever it speaks.
        if language == nil, let chosen = installed.first(where: { $0.identifier == chosen }) { return chosen }
        let systemVoice = installed.first { $0.identifier == system }
        guard let target = (language ?? systemVoice?.language ?? preferredLanguages.first).map(base), !target.isEmpty else {
            return nil
        }
        if let chosen = installed.first(where: { $0.identifier == chosen }), base(chosen.language) == target {
            return chosen
        }
        let candidates = installed.filter { base($0.language) == target }
        guard let best = candidates.map(\.quality.rawValue).max() else { return nil }
        let top = candidates.filter { $0.quality.rawValue == best }
        if let systemVoice, top.contains(where: { $0.identifier == systemVoice.identifier }) { return systemVoice }
        // No voice better than the basic ones, and the system voice is for another language: macOS's own default.
        guard best > AVSpeechSynthesisVoiceQuality.default.rawValue else { return nil }
        func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
            preferredLanguages.firstIndex { $0.caseInsensitiveCompare(voice.language) == .orderedSame } ?? preferredLanguages.count
        }
        return top.min { (rank($0), $0.name) < (rank($1), $1.name) }
    }

    /// A Mac voice's `rate` (0...1, 0.5 its own pace) and how many times its
    /// own pace it then speaks. Measured on macOS 15.5 with Samantha and
    /// Daniel, which gave the same values: the rate is not a multiplier.
    private static let macRates: [(speed: Double, rate: Float)] = [
        (0.71, 0.20), (0.77, 0.25), (0.83, 0.30), (0.91, 0.40), (1.00, 0.50), (1.29, 0.55),
        (1.59, 0.60), (1.83, 0.65), (2.11, 0.70), (2.49, 0.75), (2.80, 0.80),
    ]

    /// The `rate` at which a Mac voice speaks `speed` times its own pace.
    static func macRate(forSpeed speed: Double) -> Float {
        guard let first = macRates.first, let last = macRates.last else { return AVSpeechUtteranceDefaultSpeechRate }
        if speed <= first.speed { return first.rate }
        if speed >= last.speed { return last.rate }
        for (low, high) in zip(macRates, macRates.dropFirst()) where speed <= high.speed {
            let share = Float((speed - low.speed) / (high.speed - low.speed))
            return low.rate + (high.rate - low.rate) * share
        }
        return last.rate
    }

    /// The voice model's voice for text in `language`, or nil for one of the Mac's voices.
    static func modelVoice(for language: String?) -> (model: VoiceModel, voice: VoiceModel.Voice)? {
        modelVoice(for: language, chosen: SettingsManager.shared.readAloudVoiceIdentifier,
                   preferredLanguages: Locale.preferredLanguages, models: VoiceModelStore.shared.models)
    }

    static func modelVoice(for language: String?, chosen: String?, preferredLanguages: [String],
                           models: [VoiceModel]) -> (model: VoiceModel, voice: VoiceModel.Voice)? {
        let all = models.flatMap { model in model.voices.map { (model: model, voice: $0) } }
        // No language to go by: the reader's voice, whatever it speaks.
        if language == nil, let chosen {
            if let choice = all.first(where: { $0.voice.id == chosen }) { return choice }
            if installed.contains(where: { $0.identifier == chosen }) { return nil }
        }
        guard let target = (language ?? preferredLanguages.first).map(base), !target.isEmpty else { return nil }
        if let chosen {
            if let choice = all.first(where: { $0.voice.id == chosen }) {
                if base(choice.voice.language) == target { return choice }
            } else if !chosen.hasPrefix(VoiceModel.identifierPrefix),
                      installed.contains(where: { $0.identifier == chosen && base($0.language) == target }) {
                // The reader chose one of the Mac's voices for this language.
                return nil
            }
        }
        let candidates = all.filter { base($0.voice.language) == target }
        func rank(_ choice: (model: VoiceModel, voice: VoiceModel.Voice)) -> (Int, Int, Int, String) {
            let region = preferredLanguages.firstIndex { $0.caseInsensitiveCompare(choice.voice.language) == .orderedSame }
                ?? preferredLanguages.count
            let isDefault = VoiceModel.kokoroDefaults[choice.voice.language] == choice.voice.name
            // The reader's region, then Kokoro before Piper, then the model's best voice.
            return (region, choice.model.kind == .kokoro ? 0 : 1, isDefault ? 0 : 1, choice.voice.name)
        }
        return candidates.min { rank($0) < rank($1) }
    }

    /// "Emma — English (United Kingdom), female".
    static func label(for voice: VoiceModel.Voice) -> String {
        let region = Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language
        return "\(voice.name) — \(region)" + (voice.detail.isEmpty ? "" : ", \(voice.detail)")
    }

    /// "Jamie (Premium) — English (United Kingdom)".
    static func label(for voice: AVSpeechSynthesisVoice) -> String {
        var name = voice.name
        if !name.contains("(") {
            switch voice.quality {
            case .premium: name += " (Premium)"
            case .enhanced: name += " (Enhanced)"
            default: break
            }
        }
        let region = Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language
        return "\(name) — \(region)"
    }
}
