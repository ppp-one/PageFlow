//
//  GlassToolbar.swift
//  PageFlow
//
//  The ONE Liquid Glass toolbar kit shared by every content type's toolbar in
//  the top-chrome slot (PDF `FloatingToolbar`, Markdown `MarkdownFormatToolbar`,
//  EPUB `EPUBToolbar`), including the zoom and sidebar/Find groups they share.
//  The shell owns everything that makes the toolbars look identical — metrics
//  padding, the proximity-magnification field, the glass panel, the container
//  height — so an item set CANNOT drift visually from its sibling; only the
//  buttons inside differ.
//

import SwiftUI

/// How the top chrome folds the toolbar into its glass sphere (`ToolbarFold`).
/// The shell draws the fold; the chrome owns the state.
struct ToolbarFoldControl {
    var isOpen: Bool
    /// The trailing button pins the toolbar open (`ToolbarFold.offersPin`);
    /// otherwise it unpins and folds it.
    var offersPin: Bool
    /// The fold button: stop pinning the toolbar open and fold it.
    var onUnpin: () -> Void
    /// A click on the sphere, or the keep-open button of a peek: pin the
    /// toolbar open.
    var onPin: () -> Void
}

// Written out by hand instead of `@Entry`: the Command Line Tools have no
// SwiftUIMacros plugin, so `@Entry` only builds in Xcode.
private struct ToolbarFoldKey: EnvironmentKey {
    static let defaultValue: ToolbarFoldControl? = nil
}

extension EnvironmentValues {
    /// Set by the top chrome; nil draws the toolbar always open.
    var toolbarFold: ToolbarFoldControl? {
        get { self[ToolbarFoldKey.self] }
        set { self[ToolbarFoldKey.self] = newValue }
    }
}

/// The open toolbar's natural width, for the chrome's fold decision.
struct FloatingToolbarWidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The shared glass shell: item spacing + scale-derived padding + Dock-style
/// proximity magnification + the Liquid Glass panel + the container height.
/// In the top chrome it also folds (`ToolbarFoldEffect`).
@MainActor
struct GlassToolbarShell<Items: View>: View {
    @ViewBuilder var items: Items

    @State private var settingsManager = SettingsManager.shared

    var body: some View {
        HStack(spacing: DesignTokens.spacingXS) { items }
            .modifier(ToolbarFoldEffect(
                metrics: SettingsManager.toolbarMetrics(for: settingsManager.toolbarScale),
                magnifies: settingsManager.isToolbarMagnificationEnabled,
                showsTooltips: settingsManager.showTooltips
            ))
    }
}

/// The toolbar's layout on the fixed top bar: a plain row of buttons with the
/// bar's own background behind it. It does not fold to a sphere and it has no
/// floating glass capsule; those were hard to use on a small screen.
private struct ToolbarFoldEffect: ViewModifier {
    let metrics: SettingsManager.ToolbarMetrics
    let magnifies: Bool
    let showsTooltips: Bool

    func body(content: Content) -> some View {
        HStack(spacing: DesignTokens.spacingXS) { content }
            .padding(.horizontal, metrics.horizontalPadding)
            .fixedSize()
            .frame(height: metrics.containerHeight)
    }
}

/// The shared icon label — used by `GlassToolbarButton` AND by menu labels
/// (e.g. the PDF color palette `Menu`), so every control in the shell renders
/// the same glass glyph.
@MainActor
struct GlassToolbarLabel: View {
    let icon: String
    var interactive: Bool = true
    /// A toggle that is on draws a filled background, like a standard toolbar.
    var isOn: Bool = false

    @State private var settingsManager = SettingsManager.shared
    @State private var isHovering = false

    private var metrics: SettingsManager.ToolbarMetrics {
        SettingsManager.toolbarMetrics(for: settingsManager.toolbarScale)
    }

    private var backgroundOpacity: Double {
        if isOn { return 0.14 }
        return isHovering && interactive ? 0.07 : 0
    }

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: metrics.iconSize, weight: .regular))
            .frame(width: metrics.buttonSize, height: metrics.buttonSize)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(backgroundOpacity))
            )
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(.primary)
            .opacity(interactive ? 1 : DesignTokens.disabledControlOpacity)
            .onHover { isHovering = $0 }
    }
}

/// The shared Liquid Glass toolbar button used by BOTH the PDF `FloatingToolbar`
/// and the Markdown `MarkdownFormatToolbar`, so the two content types render the
/// same glass control in the same top-chrome slot — only the item set differs.
@MainActor
struct GlassToolbarButton: View {
    let icon: String
    let help: String
    let action: () -> Void
    var disabled: Bool = false
    /// What VoiceOver calls the button; without it, the help text.
    var label: String?
    /// For a toggle, whether it is on (announced as selected).
    var isOn: Bool?

    @State private var settingsManager = SettingsManager.shared

    var body: some View {
        Button(action: action) {
            GlassToolbarLabel(icon: icon, interactive: !disabled, isOn: isOn == true)
        }
        .buttonStyle(.plain)
        .pageFlowClickCursor()
        .disabled(disabled)
        .toolbarTooltip(help, enabled: settingsManager.showTooltips)
        // The symbol's own name ("1 magnifying glass") is no label.
        .accessibilityLabel(label ?? help)
        .accessibilityAddTraits(isOn == true ? .isSelected : [])
    }
}

extension View {
    /// Toolbar hover tooltip.
    ///
    /// When enabled, `.help(_:)` renders the native macOS help tag (≈1s hover delay,
    /// a system constant) *and* sets the VoiceOver hint. When the user disables tooltips
    /// we fall back to `.accessibilityHint(_:)` so the description still reaches VoiceOver —
    /// the visual tag is a preference, accessibility is not.
    @ViewBuilder
    func toolbarTooltip(_ text: String, enabled: Bool) -> some View {
        if enabled {
            help(text)
        } else {
            accessibilityHint(text)
        }
    }
}

/// A document type's toolbar: the buttons the reader chose in Settings, in
/// their order, less the ones this document type does not have. A thin line
/// separates one group of buttons from the next.
@MainActor
struct CustomizableToolbar<Item: View>: View {
    let kind: ToolbarDocumentKind
    /// The control for one button. It is asked only for this kind's buttons.
    @ViewBuilder var item: (ToolbarItemID) -> Item

    @State private var settingsManager = SettingsManager.shared

    var body: some View {
        let items = settingsManager.toolbarLayout.items(for: kind)
        GlassToolbarShell {
            ForEach(Array(items.enumerated()), id: \.element) { index, id in
                if index > 0, items[index - 1].group != id.group {
                    Divider().frame(height: 16)
                }
                item(id)
            }
        }
    }
}

/// One of the four zoom buttons every content toolbar shares: Zoom Out, the
/// "1" button, Zoom In and Zoom to Fit. Only the "1" button's meaning differs
/// by content type (PDF and Markdown: actual size; EPUB: reflow to fit), so
/// the caller names it.
@MainActor
struct ZoomToolbarButton: View {
    /// The "1" button.
    struct Reset {
        var label = "Actual Size"
        var help: String
        /// For a mode the reader can be in (EPUB's reflow), whether it is.
        var isOn = false
        var disabled: Bool
        var action: () -> Void
    }

    /// Fit stays selected while following the window. Content can allow repeated refitting.
    struct Fit {
        var isFitted: Bool
        /// False without a document.
        var isAvailable: Bool
        var label = "Zoom to Fit"
        var help = "Zoom to fit: scale the pages to fit the window"
        var allowsRefitting = false
        var action: () -> Void
    }

    /// `.zoomOut`, `.actualSize`, `.zoomIn` or `.zoomToFit`.
    let item: ToolbarItemID
    var canZoomOut: Bool
    var canZoomIn: Bool
    var onZoomOut: () -> Void
    var onZoomIn: () -> Void
    var reset: Reset
    var fit: Fit

    var body: some View {
        switch item {
        case .zoomOut:
            GlassToolbarButton(icon: "minus.magnifyingglass", help: "Zoom out", action: onZoomOut,
                               disabled: !canZoomOut, label: "Zoom Out")
        case .actualSize:
            GlassToolbarButton(icon: "1.magnifyingglass", help: reset.help, action: reset.action,
                               disabled: reset.disabled, label: reset.label, isOn: reset.isOn)
        case .zoomIn:
            GlassToolbarButton(icon: "plus.magnifyingglass", help: "Zoom in", action: onZoomIn,
                               disabled: !canZoomIn, label: "Zoom In")
        case .zoomToFit:
            GlassToolbarButton(
                icon: fit.isFitted
                    ? "arrow.down.forward.and.arrow.up.backward.circle.fill"
                    : "arrow.down.forward.and.arrow.up.backward.circle",
                help: fit.help,
                action: fit.action,
                disabled: !fit.isAvailable || (fit.isFitted && !fit.allowsRefitting),
                label: fit.label,
                isOn: fit.isFitted
            )
        default:
            EmptyView()
        }
    }
}

/// The sidebar toggle every content toolbar shares.
@MainActor
struct SidebarToolbarButton: View {
    @Binding var showingSidebar: Bool
    var canToggleSidebar = true

    var body: some View {
        GlassToolbarButton(
            icon: "sidebar.leading",
            help: "Show or hide the sidebar",
            action: {
                withAnimation(.easeInOut(duration: DesignTokens.animationFast)) {
                    showingSidebar.toggle()
                }
            },
            disabled: !canToggleSidebar,
            label: "Sidebar",
            isOn: showingSidebar
        )
    }
}

/// Read Aloud for a PDF or a book, and while it reads, Pause or Resume.
@MainActor
struct ReadAloudToolbarButtons: View {
    var reader: EPUBReadAloud
    var isAvailable: Bool
    var toggle: () -> Void

    var body: some View {
        GlassToolbarButton(
            icon: reader.isActive ? "speaker.slash" : reader.usesNarration ? "headphones" : "speaker.wave.2",
            help: reader.isActive ? "Stop \(reader.helpNoun)" : reader.startHelp,
            action: toggle,
            disabled: !isAvailable,
            label: reader.isActive ? reader.stopTitle : reader.usesNarration ? reader.startTitle : "Read Aloud",
            isOn: reader.isActive
        )
        if reader.isActive {
            GlassToolbarButton(
                icon: reader.state == .paused ? "play" : "pause",
                help: "\(reader.state == .paused ? "Resume" : "Pause") \(reader.helpNoun)",
                action: reader.togglePause,
                label: reader.state == .paused ? reader.resumeTitle : reader.pauseTitle
            )
        }
    }
}

/// The colours new underlines and highlights take, for a PDF or a book.
struct AnnotationColorMenu: View {
    let isUnderlineColor: (SettingsManager.ColorPreset) -> Bool
    let isHighlightColor: (SettingsManager.ColorPreset) -> Bool
    let chooseUnderline: (SettingsManager.ColorPreset) -> Void
    let chooseHighlight: (SettingsManager.ColorPreset) -> Void
    let isAvailable: Bool

    @State private var settingsManager = SettingsManager.shared

    var body: some View {
        Menu {
            Text("Underline").font(.caption)
            presets(settingsManager.underlinePresets, isChosen: isUnderlineColor, choose: chooseUnderline)
            Divider()
            Text("Highlight").font(.caption)
            presets(settingsManager.highlightPresets, isChosen: isHighlightColor, choose: chooseHighlight)
        } label: {
            GlassToolbarLabel(icon: "paintpalette", interactive: isAvailable)
        }
        .buttonStyle(.plain)
        .pageFlowClickCursor()
        .disabled(!isAvailable)
        .toolbarTooltip("Choose underline and highlight colors", enabled: settingsManager.showTooltips)
        .accessibilityLabel("Annotation Colors")
    }

    private func presets(_ presets: [SettingsManager.ColorPreset], isChosen: @escaping (SettingsManager.ColorPreset) -> Bool,
                         choose: @escaping (SettingsManager.ColorPreset) -> Void) -> some View {
        ForEach(presets) { preset in
            Button {
                choose(preset)
            } label: {
                HStack {
                    Circle().fill(Color(nsColor: preset.color)).frame(width: 12, height: 12)
                    Text(preset.name)
                    if isChosen(preset) {
                        Spacer()
                        Image(systemName: "checkmark")
                    }
                }
            }
        }
    }
}
