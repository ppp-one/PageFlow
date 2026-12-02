//
//  TopChromeView.swift
//  PageFlow
//
//  Window-level top chrome: a fixed bar with the traffic lights and tabs in
//  one row and the toolbar in a second row. It is always visible and sits
//  above the content. Rendered once per window so inactive tabs stay isolated.
//

import SwiftUI
import AppKit

struct TopChromeView: View {
    @Bindable var tabManager: TabManager
    @State private var settingsManager = SettingsManager.shared

    /// The room content keeps clear at its top for the chrome. The bar is
    /// fixed above the content now and does not float over it, so this is 0.
    /// The content views still ask, so one change here moves all of them.
    static func height(toolbarScale: Double) -> CGFloat { 0 }

    /// The full height of the fixed bar: drag strip, tab row, toolbar row and
    /// the line below them. `TabContainerView` starts the content under it.
    static func barHeight(toolbarScale: Double) -> CGFloat {
        DesignTokens.windowDragRegionHeight + tabRowHeight + toolbarRowHeight(toolbarScale: toolbarScale) + 1
    }

    /// The height of the page chip strip at the bottom of a document.
    static func bottomBarHeight(toolbarScale: Double) -> CGFloat {
        let metrics = SettingsManager.toolbarMetrics(for: toolbarScale)
        return max(
            DesignTokens.trafficLightHotspotHeight,
            metrics.containerHeight + DesignTokens.windowDragRegionHeight + DesignTokens.spacingXS
        )
    }

    /// Tall enough that the tabs line up with the window's traffic lights.
    private static let tabRowHeight = DesignTokens.trafficLightHotspotHeight - DesignTokens.windowDragRegionHeight

    private static func toolbarRowHeight(toolbarScale: Double) -> CGFloat {
        SettingsManager.toolbarMetrics(for: toolbarScale).containerHeight + DesignTokens.spacingXS
    }

    var body: some View {
        VStack(spacing: 0) {
            WindowDragArea()
                .frame(height: DesignTokens.windowDragRegionHeight)
                .frame(maxWidth: .infinity)

            // Row 1: traffic lights and tabs.
            HStack(spacing: 0) {
                trafficLightsReservedSpace
                    .padding(DesignTokens.spacingXS)

                TabSwitcherChevron(tabManager: tabManager, isInteractive: true)

                TabBarView(
                    tabManager: tabManager,
                    compactTabs: settingsManager.isCompactTabsEnabled,
                    isInteractive: true,
                    occludedTrailingWidth: 0
                )
            }
            .frame(maxWidth: .infinity)
            .frame(height: Self.tabRowHeight)

            // Row 2: the toolbar, always open, from the left edge like a
            // standard toolbar. A window too narrow for it scrolls it
            // sideways; nothing folds away or hides.
            ViewThatFits(in: .horizontal) {
                ActiveFloatingToolbar(tabManager: tabManager)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ScrollView(.horizontal, showsIndicators: false) {
                    ActiveFloatingToolbar(tabManager: tabManager)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: Self.toolbarRowHeight(toolbarScale: settingsManager.toolbarScale))
            .background(WindowDragArea())

            Divider()
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.barHeight(toolbarScale: settingsManager.toolbarScale))
        .background(Color(nsColor: .windowBackgroundColor))
        .background(WindowChromeVisibilityReporter(isTrafficLightsVisible: true))
    }

    private var trafficLightsReservedSpace: some View {
        // Reserve leading space so the tab strip clears the native window buttons.
        Color.clear
            .frame(width: DesignTokens.trafficLightClusterWidth, height: DesignTokens.trafficLightSize)
            .allowsHitTesting(false)
    }
}

/// The ONE toolbar slot, content-routed through `TabRender` — the same routing
/// authority every mount site switches over, so a future content type is a
/// compile error here too. A PDF tab shows the PDF FloatingToolbar, a Markdown
/// tab the MarkdownFormatToolbar: same Liquid Glass shell, same position,
/// different item set. Its own view so a fold or peek in the chrome (which
/// reaches the shell through the environment) never rebuilds the item set.
private struct ActiveFloatingToolbar: View {
    @Bindable var tabManager: TabManager

    var body: some View {
        switch tabManager.activeRender {
        case .pdf(let runtime):
            FloatingToolbar(
                pdfManager: runtime.pdfManager,
                annotationManager: runtime.annotationManager,
                commentManager: runtime.commentManager,
                bookmarkManager: runtime.bookmarkManager,
                onOpenFilePicker: { tabManager.openFilePicker() },
                showingOutline: $tabManager.showingOutline,
                showingComments: $tabManager.showingComments,
                onFind: { tabManager.requestFind() },
                onAddNote: { tabManager.addNoteToSelection() },
                onReadAloud: { tabManager.toggleReadAloud() }
            )
            .id(runtime.tabID)
        case .markdown(let runtime):
            MarkdownFormatToolbar(
                content: runtime.content,
                onOpenFilePicker: { tabManager.openFilePicker() },
                showingOutline: $tabManager.showingOutline,
                canFind: tabManager.canFind,
                onFind: { tabManager.requestFind() }
            )
            .id(runtime.tabID)
        case .epub(let runtime):
            EPUBToolbar(
                content: runtime.content,
                onOpenFilePicker: { tabManager.openFilePicker() },
                showingContents: $tabManager.showingOutline,
                onFind: { tabManager.requestFind() }
            )
            .id(runtime.tabID)
        case nil:
            Color.clear
        }
    }
}

private struct WindowChromeVisibilityReporter: NSViewRepresentable {
    let isTrafficLightsVisible: Bool

    func makeNSView(context: Context) -> WindowChromeVisibilityReporterView {
        let view = WindowChromeVisibilityReporterView()
        view.isTrafficLightsVisible = isTrafficLightsVisible
        return view
    }

    func updateNSView(_ nsView: WindowChromeVisibilityReporterView, context: Context) {
        nsView.isTrafficLightsVisible = isTrafficLightsVisible
    }
}

private final class WindowChromeVisibilityReporterView: NSView {
    var isTrafficLightsVisible = false {
        didSet {
            applyVisibility()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyVisibility(animated: false)
    }

    private func applyVisibility(animated: Bool = true) {
        guard let window else { return }
        let controller = WindowChromeController.attached(to: window) ?? WindowChromeController.installIfNeeded(on: window)
        controller.setTrafficLightsVisible(isTrafficLightsVisible, animated: animated)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

struct ChromeHoverSensor: NSViewRepresentable {
    private let report: (Bool) -> Void

    init(isHovered: Binding<Bool>) {
        report = { hovering in
            guard isHovered.wrappedValue != hovering else { return }
            isHovered.wrappedValue = hovering
        }
    }

    /// Reports enter/exit without storing it in view state, for a caller
    /// whose body must not re-run on every hover change.
    init(onHoverChanged: @escaping (Bool) -> Void) {
        report = onHoverChanged
    }

    func makeNSView(context: Context) -> ChromeHoverNSView {
        let view = ChromeHoverNSView()
        view.onHoverChanged = report
        return view
    }

    func updateNSView(_ nsView: ChromeHoverNSView, context: Context) {
        nsView.onHoverChanged = report
    }
}

final class ChromeHoverNSView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?
    private var isHovering = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // Re-create every call (StablePDFView pattern): a tracking area kept
        // across a window re-parent stays registered with the OLD window and
        // goes inert — installed, enabled, and silent. This is how torn-off /
        // re-hosted windows lost their hover reveal (traffic lights "gone").
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        // .activeInActiveApp, not .activeInKeyWindow: native traffic lights
        // reveal on hover in non-key windows too — a freshly torn-off window
        // isn't key until first clicked.
        let area = NSTrackingArea(
            rect: .zero,
            options: [.activeInActiveApp, .enabledDuringMouseDrag, .inVisibleRect, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        // A view that grows under or shrinks away from a resting pointer
        // gets no enter/exit event; re-read where the pointer is. A turn
        // later: AppKit updates tracking areas inside layout, and the report
        // changes the chrome's state.
        DispatchQueue.main.async { [weak self] in self?.refreshHoverState() }
    }

    override func mouseEntered(with event: NSEvent) {
        setHovering(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovering(false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // AppKit does NOT reliably re-invoke updateTrackingAreas after a
        // direct window-to-window re-parent — re-arm explicitly so the fresh
        // area registers with THIS window (verified live: areas existed but
        // never fired in the re-hosted window).
        updateTrackingAreas()
        refreshHoverState()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)

        // The area's registration belongs to the old window: drop it on ANY
        // window change, not just teardown. viewDidMoveToWindow re-arms.
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
        if newWindow == nil {
            setHovering(false)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    private func refreshHoverState() {
        guard let window else {
            setHovering(false)
            return
        }

        setHovering(bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
    }

    private func setHovering(_ hovering: Bool) {
        guard isHovering != hovering else { return }
        isHovering = hovering
        onHoverChanged?(hovering)
    }
}
