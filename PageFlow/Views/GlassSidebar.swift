//
//  GlassSidebar.swift
//  PageFlow
//
//  The ONE Liquid Glass sidebar kit shared by every content type's document
//  sidebar in the leading-overlay slot (PDF `SidebarView`, Markdown
//  `MarkdownOutlineSidebar`). The shell owns everything that makes the
//  sidebars look identical — the panel width, glass treatment, header
//  placement, list container insets, empty-state line, and close control —
//  so a content's sidebar CANNOT drift visually from its sibling; only the
//  header controls and rows inside differ. (The comments sidebar is NOT a
//  client: it is the trailing overlay with its own metrics.)
//

import SwiftUI

private struct SidebarIsDockedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True for a sidebar that sits beside the page in a fixed column (the
    /// PDF window). It then draws a plain window background, full height,
    /// with no floating glass panel.
    var sidebarIsDocked: Bool {
        get { self[SidebarIsDockedKey.self] }
        set { self[SidebarIsDockedKey.self] = newValue }
    }
}

extension View {
    /// The surface of a side panel: a plain full-height column when docked,
    /// the floating glass panel otherwise.
    @ViewBuilder
    func pageFlowSidebarSurface(docked: Bool) -> some View {
        if docked {
            self
                .frame(maxHeight: .infinity, alignment: .top)
                .background(Color(nsColor: .windowBackgroundColor))
        } else {
            self.pageFlowLiquidGlassPanel(.sidebar)
        }
    }
}

/// The shared sidebar panel: header slot above a content slot inside the ONE
/// width / padding / surface treatment.
struct GlassSidebarShell<Header: View, Content: View>: View {
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content
    @Environment(\.sidebarIsDocked) private var isDocked

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
            header
                .padding(.leading, DesignTokens.spacingMD)
                .padding(.trailing, DesignTokens.spacingSM)
                .padding(.top, DesignTokens.spacingSM)

            content
        }
        .frame(width: DesignTokens.sidebarWidth)
        .pageFlowSidebarSurface(docked: isDocked)
    }
}

/// The shared scrolling row container (outline, bookmarks, markdown outline):
/// leading-aligned rows with the ONE set of list insets on a transparent
/// scroller. Non-list sidebar content (the thumbnail grid) is not a client.
struct GlassSidebarList<Rows: View>: View {
    @ViewBuilder var rows: Rows

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { rows }
                .padding(.horizontal, DesignTokens.spacingSM)
                .padding(.bottom, DesignTokens.spacingSM)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.clear)
        .scrollContentBackground(.hidden)
    }
}

/// The shared header title ("Contents", "Bookmarks", …).
struct GlassSidebarTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.headline)
            .foregroundStyle(.primary)
    }
}

/// The shared empty-state line ("No Outline Available", "No Bookmarks").
struct GlassSidebarEmptyState: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(DesignTokens.spacingMD)
    }
}

/// The shared xmark close control in every sidebar header.
struct GlassSidebarCloseButton: View {
    /// What VoiceOver calls the button and its tooltip; the glyph alone is no label.
    var label: String = "Close Sidebar"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: DesignTokens.tabCloseButtonSize, height: DesignTokens.tabCloseButtonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pageFlowClickCursor()
        .help(label)
        .accessibilityLabel(label)
    }
}
