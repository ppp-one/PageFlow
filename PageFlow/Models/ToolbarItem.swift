//
//  ToolbarItem.swift
//  PageFlow
//
//  The buttons a toolbar can show, and the reader's choice of them.
//  One list serves all three document types (PDF, book, Markdown note), so a
//  button keeps its place from one document to the next. A toolbar skips the
//  buttons its document type does not have.
//

import Foundation

/// The document types that have a toolbar.
enum ToolbarDocumentKind: String, CaseIterable {
    case pdf
    case book
    case note

    var title: String {
        switch self {
        case .pdf: "PDF"
        case .book: "Books"
        case .note: "Notes"
        }
    }
}

enum ToolbarItemID: String, CaseIterable, Identifiable {
    case open
    case sidebar
    case find
    case panMode
    case zoomOut
    case actualSize
    case zoomIn
    case zoomToFit
    case rotate
    case underline
    case highlight
    case addNote
    case colors
    case notesPanel
    case bookmark
    case readAloud
    case textFormatting
    case pageLayout
    case table
    case checklist
    case insert
    case back
    case forward
    case previousPage
    case nextPage

    var id: Self { self }

    /// Buttons that belong together. A toolbar draws a line where the group changes.
    enum Group {
        case file, view, zoom, notes, format, history, pages
    }

    var title: String {
        switch self {
        case .open: "Open"
        case .sidebar: "Sidebar"
        case .find: "Find"
        case .panMode: "Pan Mode"
        case .zoomOut: "Zoom Out"
        case .actualSize: "Actual Size"
        case .zoomIn: "Zoom In"
        case .zoomToFit: "Zoom to Fit"
        case .rotate: "Rotate"
        case .underline: "Underline"
        case .highlight: "Highlight"
        case .addNote: "Add Note"
        case .colors: "Colors"
        case .notesPanel: "Notes List"
        case .bookmark: "Bookmark"
        case .readAloud: "Read Aloud"
        case .textFormatting: "Text Formatting"
        case .pageLayout: "Page Layout"
        case .table: "Table"
        case .checklist: "Checklist"
        case .insert: "Insert"
        case .back: "Back"
        case .forward: "Forward"
        case .previousPage: "Previous Page"
        case .nextPage: "Next Page"
        }
    }

    /// The symbol Settings shows. A toolbar can show another one for a state (a filled bookmark).
    var systemImage: String {
        switch self {
        case .open: "doc"
        case .sidebar: "sidebar.leading"
        case .find: "magnifyingglass"
        case .panMode: "hand.raised"
        case .zoomOut: "minus.magnifyingglass"
        case .actualSize: "1.magnifyingglass"
        case .zoomIn: "plus.magnifyingglass"
        case .zoomToFit: "arrow.down.forward.and.arrow.up.backward.circle"
        case .rotate: "rotate.right"
        case .underline: "underline"
        case .highlight: "highlighter"
        case .addNote: "square.and.pencil"
        case .colors: "paintpalette"
        case .notesPanel: "sidebar.trailing"
        case .bookmark: "bookmark"
        case .readAloud: "speaker.wave.2"
        case .textFormatting: "textformat.size"
        case .pageLayout: "book.pages"
        case .table: "tablecells"
        case .checklist: "checklist"
        case .insert: "plus"
        case .back: "arrow.uturn.backward"
        case .forward: "arrow.uturn.forward"
        case .previousPage: "chevron.left"
        case .nextPage: "chevron.right"
        }
    }

    var group: Group {
        switch self {
        case .open: .file
        case .sidebar, .find: .view
        case .panMode, .zoomOut, .actualSize, .zoomIn, .zoomToFit, .rotate: .zoom
        case .underline, .highlight, .addNote, .colors, .notesPanel, .bookmark, .readAloud: .notes
        case .textFormatting, .pageLayout, .table, .checklist, .insert: .format
        case .back, .forward: .history
        case .previousPage, .nextPage: .pages
        }
    }

    /// The document types whose toolbar has this button.
    var kinds: Set<ToolbarDocumentKind> {
        switch self {
        case .open, .sidebar, .find, .zoomOut, .actualSize, .zoomIn, .zoomToFit, .notesPanel:
            [.pdf, .book, .note]
        case .panMode, .rotate:
            [.pdf]
        // A PDF has no Highlight button: Add Note there highlights the
        // selection and opens its note, which is all Highlight did.
        case .highlight, .textFormatting, .pageLayout:
            [.book]
        case .underline, .addNote, .colors, .bookmark, .readAloud, .back, .forward, .previousPage, .nextPage:
            [.pdf, .book]
        case .table, .checklist, .insert:
            [.note]
        }
    }

    /// "PDF and Books", or nil for a button every document type has.
    var kindsSummary: String? {
        let names = ToolbarDocumentKind.allCases.filter(kinds.contains).map(\.title)
        guard names.count < ToolbarDocumentKind.allCases.count else { return nil }
        return names.joined(separator: " and ") + " only"
    }
}

/// The buttons the reader keeps in the toolbar, in their order.
struct ToolbarLayout: Equatable {
    private(set) var visible: [ToolbarItemID]

    /// The short default: the sidebar, Find, notes, and the one control a
    /// book and a Markdown note cannot do without. Every other button is one
    /// click away in Settings, and its command stays in the menu bar.
    static let standard = ToolbarLayout(visible: [.sidebar, .find, .addNote, .notesPanel, .textFormatting, .insert])

    init(visible: [ToolbarItemID]) {
        var seen = Set<ToolbarItemID>()
        self.visible = visible.filter { seen.insert($0).inserted }
    }

    /// From storage: names this version does not know are dropped.
    init(storedNames: [String]) {
        self.init(visible: storedNames.compactMap(ToolbarItemID.init(rawValue:)))
    }

    var storedNames: [String] { visible.map(\.rawValue) }

    /// The buttons not in the toolbar, in the catalog's order.
    var hidden: [ToolbarItemID] {
        ToolbarItemID.allCases.filter { !visible.contains($0) }
    }

    /// What one document type's toolbar shows.
    func items(for kind: ToolbarDocumentKind) -> [ToolbarItemID] {
        visible.filter { $0.kinds.contains(kind) }
    }

    /// A new button goes to the end.
    mutating func add(_ item: ToolbarItemID) {
        guard !visible.contains(item) else { return }
        visible.append(item)
    }

    mutating func remove(_ item: ToolbarItemID) {
        visible.removeAll { $0 == item }
    }

    func canMove(_ item: ToolbarItemID, by offset: Int) -> Bool {
        guard let index = visible.firstIndex(of: item) else { return false }
        return visible.indices.contains(index + offset)
    }

    /// One place earlier (-1) or later (+1).
    mutating func move(_ item: ToolbarItemID, by offset: Int) {
        guard canMove(item, by: offset), let index = visible.firstIndex(of: item) else { return }
        visible.swapAt(index, index + offset)
    }

    /// A drag in a list: the rows at `source` go in front of the row at `destination`.
    mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moved = source.filter(visible.indices.contains).map { visible[$0] }
        guard !moved.isEmpty else { return }
        let before = visible[..<min(max(destination, 0), visible.count)].filter { !moved.contains($0) }.count
        var rest = visible.filter { !moved.contains($0) }
        rest.insert(contentsOf: moved, at: before)
        visible = rest
    }
}
