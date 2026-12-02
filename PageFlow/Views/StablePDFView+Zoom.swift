import AppKit
import PDFKit
import os.log

enum PDFUserZoomIntent {
    case manual
    case autoScaling(Bool)
}

extension StablePDFView {
    /// Resolve the actual event point and require the PDF subtree to own the hit.
    /// Overlays keep their scroll events, even inside the PDF's geometric bounds.
    func frontmostEventPoint(_ event: NSEvent) -> NSPoint? {
        guard !isHiddenOrHasHiddenAncestor, let window,
              event.window == nil || event.window === window,
              let content = window.contentView else { return nil }
        // A pinch acts where the pointer is. Its event does not always carry
        // a usable window position, so the pointer itself is read for it.
        let windowPoint = event.window == nil || event.type == .magnify
            ? window.convertPoint(fromScreen: NSEvent.mouseLocation)
            : event.locationInWindow
        let point = convert(windowPoint, from: nil)
        guard bounds.contains(point) else { return nil }
        // NSView.hitTest takes coordinates in the receiver's parent.
        let hitPoint = content.superview?.convert(windowPoint, from: nil) ?? windowPoint
        guard let hit = content.hitTest(hitPoint),
              hit === self || hit.isDescendant(of: self) else { return nil }
        return point
    }

    override func zoomIn(_ sender: Any?) {
        guard canZoomIn, acceptsUserZoom() else { return }
        super.zoomIn(sender)
    }

    override func zoomOut(_ sender: Any?) {
        guard canZoomOut, acceptsUserZoom() else { return }
        super.zoomOut(sender)
    }

    @objc func actualSize(_ sender: Any?) {
        guard acceptsUserZoom() else { return }
        scaleFactor = DesignTokens.pdfDefaultScale
    }

    @objc func automaticallyResize(_ sender: Any?) {
        _ = acceptsUserZoom(.autoScaling(true))
    }

    /// PDFKit's internal scroll view receives the gesture; the existing local
    /// monitor admits it before native delivery without replacing native sizing.
    func beginUserMagnification(with event: NSEvent) -> Bool {
        guard event.magnification.isFinite else { return false }
        if event.phase == .began { isPinchAdmitted = false }
        defer {
            if event.phase == .ended || event.phase == .cancelled {
                Self.zoomLog.notice("pinch ended: scale \(self.scaleFactor), autoScales \(self.autoScales)")
                isPinchAdmitted = false
            }
        }
        // A pinch is admitted once, at its first event. Its later events go
        // straight to PDFKit: admitting each one again rewrote the zoom state
        // on every step and cancelled the gesture's progress.
        if isPinchAdmitted { return true }
        // The first event has no magnification yet. It is admitted too, so
        // the view has left Zoom to Fit before PDFKit starts to scale.
        guard event.magnification != 0 || event.phase == .began else { return false }
        let isOverPage = frontmostEventPoint(event) != nil
        isPinchAdmitted = isOverPage && acceptsUserZoom()
        if event.phase == .began {
            Self.zoomLog.notice("pinch began: eventWindow \(event.window != nil), overPage \(isOverPage), admitted \(self.isPinchAdmitted), scale \(self.scaleFactor), autoScales \(self.autoScales)")
        }
        return isPinchAdmitted
    }

    private static let zoomLog = Logger(subsystem: "com.pageflow", category: "Zoom")

    private func acceptsUserZoom(_ intent: PDFUserZoomIntent = .manual) -> Bool {
        guard document != nil, window != nil, !isHiddenOrHasHiddenAncestor,
              onUserZoom?(intent) == true else { return false }
        switch intent {
        case .manual: autoScales = false
        case .autoScaling(let enabled): autoScales = enabled
        }
        return true
    }
}
