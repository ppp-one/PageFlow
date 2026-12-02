//
//  CommentsSidebar.swift
//  PageFlow
//
//  The PDF notes list: a fixed column on the right with one card per
//  highlight. Each card shows the highlighted text and its note.
//

import SwiftUI
import AppKit

struct CommentsSidebar: View {
    @Bindable var commentManager: CommentManager
    /// The document's name, for the heading of copied notes.
    var documentTitle: String = "PDF"
    /// Highlights the selected text and opens its note.
    var onAddNote: () -> Void = {}
    let onClose: () -> Void
    @State private var didCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if commentManager.canEdit {
                Button(action: onAddNote) {
                    Label("Add Note to Selected Text", systemImage: "square.and.pencil")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, DesignTokens.spacingSM)
                .padding(.bottom, DesignTokens.spacingSM)
                .help("Select text in the page, then click here")
            }
            Divider()
            commentsList
        }
        .frame(width: DesignTokens.notesPanelWidth)
        .pageFlowSidebarSurface(docked: true)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: DesignTokens.spacingSM) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Highlights & Notes")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(countLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: copyAll) {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pageFlowClickCursor()
            .disabled(commentManager.comments.isEmpty)
            .help("Copy all highlights and notes as Markdown")
            .accessibilityLabel("Copy All Notes")
            GlassSidebarCloseButton(label: "Hide Highlights & Notes", action: onClose)
        }
        .padding(.leading, DesignTokens.spacingMD)
        .padding(.trailing, DesignTokens.spacingSM)
        .padding(.vertical, DesignTokens.spacingSM)
    }

    private var countLabel: String {
        let count = commentManager.comments.count
        let notes = commentManager.comments.filter { !$0.text.isEmpty }.count
        if count == 0 { return "No highlights" }
        return "\(count) highlight\(count == 1 ? "" : "s"), \(notes) with a note"
    }

    private func copyAll() {
        let markdown = commentManager.notesMarkdown(title: documentTitle)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            didCopy = false
        }
    }

    // MARK: - Comments List

    private var commentsList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: DesignTokens.spacingSM) {
                    if commentManager.comments.isEmpty {
                        emptyState
                    } else {
                        ForEach(commentManager.sortedComments) { comment in
                            CommentBubbleView(
                                comment: comment,
                                presentation: commentManager.presentation(for: comment.id),
                                annotationOwner: commentManager,
                                isSelected: commentManager.selectedCommentID == comment.id,
                                isEditing: commentManager.editingCommentID == comment.id,
                                focusRevision: commentManager.editingRevision,
                                canEdit: commentManager.canEdit,
                                onSelect: { commentManager.selectComment(comment.id) },
                                onStartEditing: { commentManager.startEditing(comment.id) },
                                onTextChange: { commentManager.updateComment(comment.id, text: $0) },
                                onColorChange: { commentManager.updateCommentColor(comment.id, color: $0) },
                                onStopEditing: { commentManager.stopEditing() },
                                onDelete: { commentManager.deleteComment(comment.id) }
                            )
                            .id(comment.id)
                        }
                    }
                }
                .padding(.horizontal, DesignTokens.spacingSM)
                .padding(.vertical, DesignTokens.spacingSM)
            }
            .scrollContentBackground(.hidden)
            .onChange(of: commentManager.selectedCommentID, initial: true) { _, id in
                guard let id else { return }
                withAnimation(.easeInOut(duration: DesignTokens.animationFast)) { proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: commentManager.editingRevision, initial: true) {
                guard let id = commentManager.editingCommentID else { return }
                withAnimation(.easeInOut(duration: DesignTokens.animationFast)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: DesignTokens.spacingSM) {
            Image(systemName: "highlighter")
                .font(.system(size: 24))
                .foregroundStyle(.tertiary)
            Text("No highlights yet")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(addHighlightHint)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DesignTokens.spacingXL)
        .padding(.horizontal, DesignTokens.spacingMD)
    }

    /// Names the Highlight shortcut as the user has it bound, not the default.
    private var addHighlightHint: String {
        "Select text in the page. Then click Add Note and type your note here."
    }

}

// MARK: - PDF Comment Card

struct CommentBubbleView: View {
    let comment: CommentModel
    let presentation: CommentManager.Presentation?
    var annotationOwner: AnyObject? = nil
    let isSelected: Bool
    let isEditing: Bool
    let focusRevision: Int
    let canEdit: Bool
    let onSelect: () -> Void
    let onStartEditing: () -> Void
    let onTextChange: (String) -> Void
    let onColorChange: (NSColor) -> Void
    let onStopEditing: () -> Void
    let onDelete: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private func resolved(_ color: NSColor) -> NSColor {
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        var result = color
        appearance?.performAsCurrentDrawingAppearance { result = color.usingColorSpace(.sRGB) ?? color }
        return result
    }

    var body: some View {
        let ink = resolved(.textColor)
        AnnotationNoteCard(
            pageLabel: "Page \(comment.pageIndex + 1)",
            accessibilityLabel: "Highlight on page \(comment.pageIndex + 1)", deleteLabel: "Delete Highlight and Note",
            excerpt: presentation?.excerpt, annotationColor: presentation?.color ?? DesignTokens.commentHighlightColor,
            surface: resolved(.textBackgroundColor), ink: ink, colorScheme: colorScheme,
            isSelected: isSelected, isEditing: isEditing, canEdit: canEdit,
            onSelect: onSelect, onEdit: onStartEditing, onDelete: onDelete,
            excerptLines: (resting: 3, editing: 8), editsOnClick: true
        ) {
            if isEditing && canEdit {
                VStack(alignment: .leading, spacing: DesignTokens.spacingSM) {
                    AnnotationNoteTextEditor(text: Binding(get: { comment.text }, set: onTextChange),
                        placeholder: "Type a note...", accessibilityLabel: "Note",
                        annotationOwner: annotationOwner, textColor: ink, colorScheme: colorScheme,
                        focusRevision: focusRevision, onDone: onStopEditing)
                    HStack(spacing: DesignTokens.spacingSM) {
                        AnnotationNoteColors(color: Binding(
                            get: { presentation?.color ?? DesignTokens.commentHighlightColor },
                            set: onColorChange), presets: SettingsManager.shared.highlightPresets)
                        Spacer()
                        Button("Done", action: onStopEditing)
                            .controlSize(.small)
                            .help("Finish the note (Return). Shift-Return starts a new line.")
                    }
                }
            } else if comment.text.isEmpty {
                Text(canEdit ? "Click to add a note" : "No note")
                    .font(.system(size: DesignTokens.commentFontSize))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                MathTextView(text: comment.text, textColor: ink)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - Click Catcher

/// Deterministic single- vs double-click discrimination via AppKit. SwiftUI's
/// `TapGesture(count:)` + `.exclusively` compose unreliably on macOS — a double-click
/// can register as separate single clicks, so editing a comment needed a third click.
/// `NSClickGestureRecognizer` with `require(toFail:)` gives a clean either/or: the
/// single fires only if the double fails. Sits in the bubble's background, so the
/// (non-interactive) text content's clicks fall through to it while the close button
/// and context menu layered in front keep working; it's omitted while editing so the
/// text editor receives clicks directly.
struct ClickCatcher: NSViewRepresentable {
    let onSingleClick: () -> Void
    /// nil: there is no double-click action, so a click acts at once and does
    /// not wait to learn whether a second click follows.
    let onDoubleClick: (() -> Void)?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let single = NSClickGestureRecognizer(target: context.coordinator,
                                              action: #selector(Coordinator.handleSingle))
        single.numberOfClicksRequired = 1
        single.delegate = context.coordinator
        view.addGestureRecognizer(single)
        if onDoubleClick != nil {
            let double = NSClickGestureRecognizer(target: context.coordinator,
                                                  action: #selector(Coordinator.handleDouble))
            double.numberOfClicksRequired = 2
            double.delegate = context.coordinator
            view.addGestureRecognizer(double)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onSingle = onSingleClick
        context.coordinator.onDouble = onDoubleClick ?? {}
    }

    func makeCoordinator() -> Coordinator { Coordinator(onSingleClick, onDoubleClick ?? {}) }

    final class Coordinator: NSObject, NSGestureRecognizerDelegate {
        var onSingle: () -> Void
        var onDouble: () -> Void
        init(_ onSingle: @escaping () -> Void, _ onDouble: @escaping () -> Void) {
            self.onSingle = onSingle
            self.onDouble = onDouble
        }
        @objc func handleSingle() { onSingle() }
        @objc func handleDouble() { onDouble() }

        // AppKit has no require(toFail:); express it via the delegate so the 1-click
        // recognizer only succeeds once the 2-click recognizer has failed. A clean
        // double-click then fires the double handler alone (no stray single).
        func gestureRecognizer(_ recognizer: NSGestureRecognizer,
                               shouldRequireFailureOf other: NSGestureRecognizer) -> Bool {
            guard let recognizer = recognizer as? NSClickGestureRecognizer,
                  let other = other as? NSClickGestureRecognizer else { return false }
            return recognizer.numberOfClicksRequired == 1 && other.numberOfClicksRequired == 2
        }
    }
}
