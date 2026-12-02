//
//  PDFReadAloud.swift
//  PageFlow
//
//  Read Aloud for a PDF: the engine a book uses (EPUBReadAloud), with a page
//  standing in for a chapter. It reads from the selection, or from the top
//  of the page in view, to the end of the selection or the document, and the
//  view paints the sentence and the word being spoken and keeps them in view.
//

import AppKit
import PDFKit

@MainActor
final class PDFReadAloud {
    /// What the view paints: the sentence, and the word in it once the voice reaches one.
    struct Spoken {
        let page: PDFPage
        let sentence: PDFSelection
        let word: PDFSelection?
    }

    /// The engine. Its state drives the toolbar button and the menu.
    let reader = EPUBReadAloud()
    weak var pdfManager: PDFManager?
    /// Set by the view: paints the words, or clears them for nil.
    var onSpoken: ((Spoken?) -> Void)?

    /// How many pages are searched for words before the document counts as having none.
    private static let pagesSearchedForWords = 200

    /// How many pages are looked at to learn what the document's text needs.
    private static let pagesSampled = 40

    private var texts: [Int: PDFSpokenText] = [:]
    // What this document's text needs before a voice gets it (PDFSpokenText.swift).
    private var furniture = PDFPageFurniture.none
    private var glyphs = PDFGlyphRepair.none
    private var superscriptCitations = false
    /// The document being read. Read Aloud stops if another one takes its place.
    private var documentID: ObjectIdentifier?
    private var observer: NSObjectProtocol?

    init() {
        reader.chapterCount = { [weak self] in self?.document?.pageCount ?? 0 }
        reader.chapterText = { [weak self] in self?.text(ofPage: $0)?.text }
        reader.startPosition = { [weak self] in self?.startPosition }
        reader.stopPosition = { [weak self] in self?.stopPosition }
        // The engine posts this on every move of the voice and when it stops.
        observer = NotificationCenter.default.addObserver(forName: .epubPageMarksDidChange, object: reader, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.spokenChanged() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private var document: PDFDocument? { pdfManager?.document }

    /// Starts, or stops when it is reading. False when there are no words to read.
    @discardableResult
    func toggle() -> Bool {
        if reader.isActive {
            reader.stop()
            return true
        }
        return start()
    }

    func stop() {
        reader.stop()
    }

    private func start() -> Bool {
        guard let document, let start = startPosition else { return false }
        texts = [:]
        documentID = ObjectIdentifier(document)
        learn(from: document, around: start.chapter)
        let limit = stopPosition
        let last = min(limit?.chapter ?? document.pageCount - 1, start.chapter + Self.pagesSearchedForWords)
        guard start.chapter <= last, (start.chapter...last).contains(where: { text(ofPage: $0)?.hasWords == true }) else {
            return false
        }
        reader.start(at: start, until: limit)
        return true
    }

    private func text(ofPage index: Int) -> PDFSpokenText? {
        if let text = texts[index] { return text }
        guard let page = document?.page(at: index) else { return nil }
        let text = PDFSpokenText(page: page.string ?? "", furniture: furniture, glyphs: glyphs,
                                 superscriptCitations: superscriptCitations)
        texts[index] = text
        return text
    }

    /// Reads a run of pages around the start to learn the document's repeated
    /// lines, the letters its font gives wrong codes for, and how it marks citations.
    private func learn(from document: PDFDocument, around page: Int) {
        let first = max(0, min(page - Self.pagesSampled / 8, document.pageCount - Self.pagesSampled))
        let pages = (first..<min(document.pageCount, first + Self.pagesSampled)).map { document.page(at: $0)?.string ?? "" }
        furniture = PDFPageFurniture(pages: pages)
        let sample = pages.joined(separator: "\n")
        glyphs = PDFGlyphRepair.learned(from: sample, language: EPUBReadAloud.language(of: sample as NSString))
        var repaired = MappedUnits(units: Array(sample.utf16), map: Array(0..<sample.utf16.count))
        glyphs.apply(to: &repaired)
        superscriptCitations = ScienceSpeech.hasSuperscriptCitations(
            in: String(utf16CodeUnits: repaired.units, count: repaired.units.count))
    }

    // MARK: - Where it reads

    private var selection: PDFSelection? {
        guard let selection = pdfManager?.liveSelectionProvider?(), selection.string?.isEmpty == false else { return nil }
        return selection
    }

    /// A selection's first or last place on one of its pages.
    private func position(of selection: PDFSelection, on page: PDFPage, atEnd: Bool) -> EPUBTextPosition? {
        guard let document, let text = Optional(document.index(for: page)).flatMap({ $0 == NSNotFound ? nil : text(ofPage: $0) }) else {
            return nil
        }
        let ranges = (0..<selection.numberOfTextRanges(on: page)).map { selection.range(at: $0, on: page) }
        guard let first = ranges.map(\.location).min(), let last = ranges.map({ NSMaxRange($0) }).max() else { return nil }
        return EPUBTextPosition(chapter: document.index(for: page), offset: text.offset(forPageOffset: atEnd ? last : first))
    }

    /// The selection's start, else the top of the page in view.
    private var startPosition: EPUBTextPosition? {
        guard let document, document.pageCount > 0 else { return nil }
        if let selection, let page = selection.pages.first, let position = position(of: selection, on: page, atEnd: false) {
            return position
        }
        let page = min(max(pdfManager?.currentPageIndex ?? 0, 0), document.pageCount - 1)
        return EPUBTextPosition(chapter: page, offset: 0)
    }

    /// The selection's end, else the document's.
    private var stopPosition: EPUBTextPosition? {
        guard let selection, let page = selection.pages.last else { return nil }
        return position(of: selection, on: page, atEnd: true)
    }

    // MARK: - Painting

    private func spokenChanged() {
        guard let spoken = reader.spoken else {
            onSpoken?(nil)
            return
        }
        guard let document, ObjectIdentifier(document) == documentID, let page = document.page(at: spoken.chapter),
              let text = texts[spoken.chapter] else {
            // The document changed under the voice. Not from inside the engine's own step.
            DispatchQueue.main.async { [weak self] in self?.reader.stop() }
            return
        }
        guard let sentence = text.pageRange(for: spoken.sentence).flatMap({ page.selection(for: $0) }) else {
            onSpoken?(nil)
            return
        }
        let word = spoken.word.flatMap { text.pageRange(for: $0) }.flatMap { page.selection(for: $0) }
        onSpoken?(Spoken(page: page, sentence: sentence, word: word))
    }
}
