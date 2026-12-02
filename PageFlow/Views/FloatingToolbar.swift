//
//  FloatingToolbar.swift
//  PageFlow
//
//  The PDF item set for the shared top-chrome toolbar slot: document, zoom,
//  annotation, and page-navigation controls inside the shared
//  `GlassToolbarShell` (see GlassToolbar.swift).
//

import SwiftUI

/// The one labelled button in the toolbar: the main way to take a note.
struct AddNoteToolbarButton: View {
    let action: () -> Void
    var disabled = false
    var help = "Select text, then click here to highlight it and write a note"
    @State private var settingsManager = SettingsManager.shared

    var body: some View {
        let metrics = SettingsManager.toolbarMetrics(for: settingsManager.toolbarScale)
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "square.and.pencil")
                Text("Add Note")
            }
            .font(.system(size: max(11, metrics.iconSize - 2), weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: metrics.buttonSize - 2)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor))
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .opacity(disabled ? DesignTokens.disabledControlOpacity : 1)
        }
        .buttonStyle(.plain)
        .pageFlowClickCursor()
        .disabled(disabled)
        .toolbarTooltip(help, enabled: settingsManager.showTooltips)
        .accessibilityLabel("Add Note")
    }
}

struct FloatingToolbar: View {
    @Bindable var pdfManager: PDFManager
    @Bindable var annotationManager: AnnotationManager
    @Bindable var commentManager: CommentManager
    @Bindable var bookmarkManager: BookmarkManager
    var onOpenFilePicker: () -> Void
    @Binding var showingOutline: Bool
    @Binding var showingComments: Bool
    var onFind: () -> Void
    var onAddNote: () -> Void = {}
    var onReadAloud: () -> Void = {}
    @State private var settingsManager = SettingsManager.shared

    private var isBookmarked: Bool { bookmarkManager.isBookmarked(pdfManager.currentPageIndex) }

    var body: some View {
        CustomizableToolbar(kind: .pdf) { item in button(for: item) }
    }

    @ViewBuilder
    private func button(for item: ToolbarItemID) -> some View {
        switch item {
        case .open:
            GlassToolbarButton(icon: "doc", help: "Open a document", action: onOpenFilePicker, label: "Open")
        case .sidebar:
            SidebarToolbarButton(showingSidebar: $showingOutline, canToggleSidebar: pdfManager.hasDocument)
        case .find:
            GlassToolbarButton(icon: "magnifyingglass", help: "Find", action: onFind,
                               disabled: !pdfManager.hasDocument, label: "Find")
        case .panMode:
            GlassToolbarButton(
                icon: pdfManager.interactionMode == .pan ? "cursorarrow" : "hand.raised",
                help: "Switch between pan and text selection",
                action: { pdfManager.interactionMode = pdfManager.interactionMode == .pan ? .select : .pan },
                disabled: !pdfManager.hasDocument,
                label: "Pan",
                isOn: pdfManager.interactionMode == .pan
            )
        case .zoomOut, .actualSize, .zoomIn, .zoomToFit:
            ZoomToolbarButton(
                item: item,
                canZoomOut: pdfManager.canZoomOut,
                canZoomIn: pdfManager.canZoomIn,
                onZoomOut: { pdfManager.zoomOut() },
                onZoomIn: { pdfManager.zoomIn() },
                reset: .init(help: "Actual size (100%)", disabled: !pdfManager.canResetZoom,
                             action: { pdfManager.resetZoom() }),
                fit: .init(isFitted: pdfManager.isAutoScaling, isAvailable: pdfManager.hasDocument,
                           action: { pdfManager.zoomToFit() })
            )
        case .rotate:
            GlassToolbarButton(
                icon: "rotate.right",
                help: "Rotate page clockwise",
                action: { pdfManager.rotateClockwise() },
                disabled: !pdfManager.permissions.editPages,
                label: "Rotate"
            )
        case .underline:
            GlassToolbarButton(
                icon: "underline",
                help: "Underline the selected text",
                action: { annotationManager.underlineSelection(color: annotationManager.underlineColor) },
                disabled: !pdfManager.permissions.annotate || !annotationManager.hasSelection,
                label: "Underline"
            )
        case .addNote:
            AddNoteToolbarButton(action: onAddNote, disabled: !pdfManager.hasDocument || !pdfManager.permissions.annotate)
        case .colors:
            AnnotationColorMenu(
                isUnderlineColor: { $0.color.isEqual(to: annotationManager.underlineColor) },
                isHighlightColor: { $0.color.isEqual(to: annotationManager.highlightColor) },
                chooseUnderline: { annotationManager.underlineColor = $0.color },
                chooseHighlight: { annotationManager.highlightColor = $0.color },
                isAvailable: pdfManager.hasDocument
            )
        case .notesPanel:
            GlassToolbarButton(
                icon: "sidebar.trailing",
                help: "Show or hide the highlights and notes list",
                action: { showingComments.toggle() },
                disabled: !pdfManager.hasDocument,
                label: "Highlights and Notes",
                isOn: showingComments
            )
        case .bookmark:
            GlassToolbarButton(
                icon: isBookmarked ? "bookmark.fill" : "bookmark",
                help: "Add or remove a bookmark on this page",
                action: { bookmarkManager.toggleBookmark(at: pdfManager.currentPageIndex) },
                disabled: !pdfManager.hasDocument,
                label: "Bookmark",
                isOn: isBookmarked
            )
        case .readAloud:
            ReadAloudToolbarButtons(reader: pdfManager.readAloud.reader, isAvailable: pdfManager.hasDocument,
                                    toggle: onReadAloud)
        case .back:
            GlassToolbarButton(icon: "arrow.uturn.backward", help: "Go back", action: { pdfManager.goBack() },
                               disabled: !pdfManager.canGoBack, label: "Back")
        case .forward:
            GlassToolbarButton(icon: "arrow.uturn.forward", help: "Go forward", action: { pdfManager.goForward() },
                               disabled: !pdfManager.canGoForward, label: "Forward")
        case .previousPage:
            GlassToolbarButton(icon: "chevron.left", help: "Previous page", action: { pdfManager.previousPage() },
                               disabled: !pdfManager.hasDocument || pdfManager.currentPageIndex == 0,
                               label: "Previous Page")
        case .nextPage:
            GlassToolbarButton(icon: "chevron.right", help: "Next page", action: { pdfManager.nextPage() },
                               disabled: !pdfManager.hasDocument || pdfManager.currentPageIndex >= pdfManager.pageCount - 1,
                               label: "Next Page")
        // Not PDF buttons (`ToolbarItemID.kinds`).
        case .highlight, .textFormatting, .pageLayout, .table, .checklist, .insert:
            EmptyView()
        }
    }
}
