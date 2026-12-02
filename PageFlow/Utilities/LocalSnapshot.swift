//
//  LocalSnapshot.swift
//  PageFlow
//
//  Test-only helper for the local SwiftPM build (scripts/build-local.sh with
//  PAGEFLOW_LOCAL_SNAPSHOT=1). It is compiled only into the separate
//  "PageFlowSnapshot" test app, never into the normal app.
//
//  It opens one PDF from the app's own temporary folder, runs the highlight
//  and note steps, and saves pictures of the window after each step. This
//  lets a build be checked without Screen Recording permission.
//
//  Environment:
//    PAGEFLOW_SNAPSHOT_DOC   file name of a PDF in the sandbox tmp folder
//
//  Output: <sandbox tmp>/pageflow-snap/*.png and log.txt
//

#if LOCAL_SNAPSHOT
import AppKit
import AVFoundation
import PDFKit

enum LocalSnapshot {
    private static var log: [String] = []
    private static var output: URL { FileManager.default.temporaryDirectory.appendingPathComponent("pageflow-snap", isDirectory: true) }

    static var isRequested: Bool { ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_DOC"] != nil }

    static func startIfRequested() {
        guard let name = ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_DOC"] else { return }
        Task { @MainActor in
            await run(documentName: name)
            try? log.joined(separator: "\n").write(to: output.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    private static func flushLog() {
        try? log.joined(separator: "\n").write(to: output.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private static var window: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.styleMask.contains(.titled) }
    }

    private static func snap(_ name: String, of other: NSWindow? = nil) {
        guard let window = other ?? window, let view = window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            log.append("\(name): no window")
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("\(name).png"))
        let responder = window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
        log.append("\(name): window \(Int(view.bounds.width))x\(Int(view.bounds.height)), firstResponder \(responder)")
        flushLog()
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let match = view as? T, !match.isHiddenOrHasHiddenAncestor { return match }
        for subview in view.subviews {
            if let match = find(type, in: subview) { return match }
        }
        return nil
    }

    /// A pinch on the page: begin, five steps, end, sent through the app's
    /// normal event path so the zoom monitor and PDFKit both see it.
    private static func pinch(_ pdfView: StablePDFView, runtime: TabRuntime) async {
        guard let window = pdfView.window else { return }
        let center = pdfView.convert(NSPoint(x: pdfView.bounds.midX, y: pdfView.bounds.midY), to: nil)
        let probe = NSEvent.mouseEvent(with: .mouseMoved, location: center, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        let hit = window.contentView.flatMap { content in
            content.hitTest(content.superview?.convert(center, from: nil) ?? center)
        }
        log.append("pinch: hit \(hit.map { String(describing: type(of: $0)) } ?? "nil"), "
            + "frontmost \(probe.flatMap { pdfView.frontmostEventPoint($0) } != nil), "
            + "scale \(pdfView.scaleFactor), autoScales \(pdfView.autoScales), manager \(runtime.pdfManager.scaleFactor) auto \(runtime.pdfManager.isAutoScaling), "
            + "range \(pdfView.minScaleFactor)...\(pdfView.maxScaleFactor)")
        let steps: [(NSEvent.Phase, CGFloat)] = [(.began, 0)] + Array(repeating: (.changed, 0.08), count: 5) + [(.ended, 0)]
        flushLog()
        // Sent from plain run-loop callbacks, as real events are, and not
        // from inside this Swift task.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            for (index, step) in steps.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 * Double(index + 1)) {
                    // A gesture event has no public constructor. These are the
                    // event-record fields AppKit reads for a pinch.
                    let onScreen = window.convertPoint(toScreen: center)
                    let screenHeight = NSScreen.screens.first?.frame.height ?? 0
                    let cgPoint = CGPoint(x: onScreen.x, y: screenHeight - onScreen.y)
                    if let cg = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: cgPoint, mouseButton: .left),
                       let type = CGEventType(rawValue: 29),
                       let hidType = CGEventField(rawValue: 110), let zoom = CGEventField(rawValue: 113),
                       let phaseField = CGEventField(rawValue: 132),
                       let under = CGEventField(rawValue: 91), let target = CGEventField(rawValue: 92) {
                        cg.type = type
                        cg.setIntegerValueField(hidType, value: 8)
                        cg.setDoubleValueField(zoom, value: Double(step.1))
                        cg.setIntegerValueField(phaseField, value: step.0 == .began ? 1 : step.0 == .ended ? 4 : 2)
                        cg.setIntegerValueField(under, value: Int64(window.windowNumber))
                        cg.setIntegerValueField(target, value: Int64(window.windowNumber))
                        if let windowID = CGEventField(rawValue: 51) {
                            cg.setIntegerValueField(windowID, value: Int64(window.windowNumber))
                        }
                        cg.location = cgPoint
                        if let event = NSEvent(cgEvent: cg) {
                            if index == 1 {
                                log.append("pinch event: type \(event.type.rawValue), window \(event.window != nil), "
                                    + "magnification \(event.magnification), phase \(event.phase.rawValue), at \(event.locationInWindow)")
                            }
                            NSApp.sendEvent(event)
                        } else if index == 1 { log.append("pinch event: NSEvent(cgEvent:) gave nil") }
                    } else if index == 1 { log.append("pinch event: could not build") }
                    if index == steps.count - 1 { done.resume() }
                }
            }
        }
        flushLog()
        await pause(0.8)
        // The app's own part of a pinch, without the gesture: admit a manual
        // zoom, then change the scale as PDFKit does while the fingers move.
        let admitted = pdfView.onUserZoom?(.manual)
        pdfView.autoScales = false
        log.append("zoom admit: \(String(describing: admitted)), autoScales \(pdfView.autoScales), manager auto \(runtime.pdfManager.isAutoScaling)")
        for _ in 0..<4 {
            pdfView.scaleFactor *= 1.1
            await pause(0.05)
        }
        log.append("zoom during: scale \(pdfView.scaleFactor), manager \(runtime.pdfManager.scaleFactor)")
        await pause(0.8)
        log.append("zoom settled: scale \(pdfView.scaleFactor), autoScales \(pdfView.autoScales), manager \(runtime.pdfManager.scaleFactor) auto \(runtime.pdfManager.isAutoScaling)")
        let scrolls = [pdfView.enclosingScrollView].compactMap { $0 } + (find(NSScrollView.self, in: pdfView).map { [$0] } ?? [])
        log.append("scroll views: " + scrolls.map { "allowsMagnification \($0.allowsMagnification) \($0.minMagnification)...\($0.maxMagnification)" }.joined(separator: "; "))
        log.append("pinch after: scale \(pdfView.scaleFactor), autoScales \(pdfView.autoScales), manager \(runtime.pdfManager.scaleFactor) auto \(runtime.pdfManager.isAutoScaling)")
        snap("5b-after-pinch")
    }

    private static func magnifyEvent(in window: NSWindow, at center: NSPoint, phase: NSEvent.Phase, amount: CGFloat) -> NSEvent? {
        let onScreen = window.convertPoint(toScreen: center)
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let cgPoint = CGPoint(x: onScreen.x, y: screenHeight - onScreen.y)
        guard let cg = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: cgPoint, mouseButton: .left),
              let type = CGEventType(rawValue: 29),
              let hidType = CGEventField(rawValue: 110), let zoom = CGEventField(rawValue: 113),
              let phaseField = CGEventField(rawValue: 132), let windowID = CGEventField(rawValue: 51) else { return nil }
        cg.type = type
        cg.setIntegerValueField(hidType, value: 8)
        cg.setDoubleValueField(zoom, value: Double(amount))
        cg.setIntegerValueField(phaseField, value: phase == .began ? 1 : phase == .ended ? 4 : 2)
        cg.setIntegerValueField(windowID, value: Int64(window.windowNumber))
        return NSEvent(cgEvent: cg)
    }

    /// Hands a pinch straight to the view under the page centre, the way
    /// AppKit routes a gesture. `manualFrom` is the step at which the view
    /// leaves Zoom to Fit: 0 is the first event of the pinch, 1 the second.
    private static func nativePinch(_ pdfView: StablePDFView, manualFrom: Int, label: String, runtime: TabRuntime? = nil) async {
        guard let window = pdfView.window, let content = window.contentView else { return }
        let center = pdfView.convert(NSPoint(x: pdfView.bounds.midX, y: pdfView.bounds.midY), to: nil)
        guard let target = content.hitTest(content.superview?.convert(center, from: nil) ?? center) else { return }
        // With a runtime, the app's own state takes part, as in real use:
        // Zoom to Fit first, then the app admits the pinch mid-gesture.
        if let runtime { runtime.pdfManager.zoomToFit() } else { pdfView.autoScales = true }
        await pause(0.6)
        let before = pdfView.scaleFactor
        let steps: [(NSEvent.Phase, CGFloat)] = [(.began, 0)] + Array(repeating: (.changed, 0.08), count: 5) + [(.ended, 0)]
        for (index, step) in steps.enumerated() {
            if index == manualFrom {
                if runtime != nil { _ = pdfView.onUserZoom?(.manual) }
                pdfView.autoScales = false
            }
            if let event = magnifyEvent(in: window, at: center, phase: step.0, amount: step.1) { target.magnify(with: event) }
            await pause(0.05)
        }
        await pause(0.5)
        log.append("native pinch (\(label)): target \(type(of: target)), scale \(before) -> \(pdfView.scaleFactor), autoScales \(pdfView.autoScales)"
            + (runtime.map { ", manager \($0.pdfManager.scaleFactor) auto \($0.pdfManager.isAutoScaling)" } ?? ""))
        flushLog()
    }

    /// A pinch like a real trackpad's: many small steps a few milliseconds
    /// apart, each one passed through the app's admission first, as the
    /// event monitor does. Sent from run-loop callbacks, not a Swift task.
    private static func fastPinch(_ pdfView: StablePDFView, runtime: TabRuntime, count: Int, amount: CGFloat, label: String, admitEveryStep: Bool = true) async {
        guard let window = pdfView.window, let content = window.contentView else { return }
        let center = pdfView.convert(NSPoint(x: pdfView.bounds.midX, y: pdfView.bounds.midY), to: nil)
        guard let target = content.hitTest(content.superview?.convert(center, from: nil) ?? center) else { return }
        let before = pdfView.scaleFactor
        let steps: [(NSEvent.Phase, CGFloat)] = [(.began, 0)] + Array(repeating: (.changed, amount), count: count) + [(.ended, 0)]
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            for (index, step) in steps.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.008 * Double(index + 1)) {
                    if let event = magnifyEvent(in: window, at: center, phase: step.0, amount: step.1) {
                        if admitEveryStep ? (step.1 != 0 || step.0 == .began) : step.0 == .began {
                            _ = pdfView.onUserZoom?(.manual)
                            pdfView.autoScales = false
                        }
                        target.magnify(with: event)
                    }
                    if index == steps.count - 1 { done.resume() }
                }
            }
        }
        await pause(0.8)
        let expected = before * pow(1 + amount, CGFloat(count))
        log.append("fast pinch (\(label)): scale \(before) -> \(pdfView.scaleFactor), expected about \(expected), manager \(runtime.pdfManager.scaleFactor)")
        flushLog()
    }

    /// PAGEFLOW_SNAPSHOT_MODE=toolbar: the toolbar with its default buttons
    /// and with all of them, for each document type, and the Settings pane.
    private static func runToolbar(documentName: String, manager: TabManager) async {
        let settings = SettingsManager.shared
        let tmp = FileManager.default.temporaryDirectory
        settings.resetToolbarLayout()
        log.append("default: \(settings.toolbarLayout.storedNames)")
        window?.setFrame(NSRect(x: 60, y: 60, width: 1280, height: 500), display: true)
        manager.openDocument(url: tmp.appendingPathComponent(documentName), isSecurityScoped: false)
        await pause(3)
        snap("t1-pdf-default")
        settings.toolbarLayout = ToolbarLayout(visible: ToolbarItemID.allCases)
        await pause(0.6)
        snap("t2-pdf-all")
        window?.setFrame(NSRect(x: 60, y: 60, width: 640, height: 500), display: true)
        await pause(0.8)
        snap("t3-pdf-all-narrow")
        window?.setFrame(NSRect(x: 60, y: 60, width: 1280, height: 500), display: true)

        for (index, extra) in (ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_EXTRA"] ?? "").split(separator: ",").enumerated() {
            manager.openDocument(url: tmp.appendingPathComponent(String(extra)), isSecurityScoped: false)
            await pause(3)
            log.append("extra \(extra): \(String(describing: manager.activeRender).prefix(40))")
            snap("t4-\(index)-all")
            settings.resetToolbarLayout()
            await pause(0.6)
            snap("t4-\(index)-default")
            settings.toolbarLayout = ToolbarLayout(visible: ToolbarItemID.allCases)
        }
        settings.resetToolbarLayout()

        // The model, as the Settings rows drive it.
        var layout = ToolbarLayout.standard
        layout.move(.addNote, by: -1)
        layout.remove(.find)
        layout.add(.bookmark)
        layout.add(.bookmark)
        log.append("move/remove/add: \(layout.storedNames)")
        layout.move(fromOffsets: IndexSet(integer: 0), toOffset: layout.visible.count)
        log.append("drag first to end: \(layout.storedNames)")
        layout.move(fromOffsets: IndexSet(integer: layout.visible.count - 1), toOffset: 0)
        log.append("drag last to start: \(layout.storedNames)")
        log.append("unknown names dropped: \(ToolbarLayout(storedNames: ["find", "gone", "find", "sidebar"]).storedNames)")
        log.append("pdf items of all: \(ToolbarLayout(visible: ToolbarItemID.allCases).items(for: .pdf).map(\.rawValue))")

        // A saved choice is read back by a new settings object.
        settings.toolbarLayout = layout
        log.append("stored: \(settings.defaults.stringArray(forKey: "settings.toolbarItems") ?? []), "
            + "reloaded: \(SettingsManager(defaults: settings.defaults).toolbarLayout.storedNames)")
        settings.toolbarLayout = ToolbarLayout(visible: [])
        log.append("empty reloaded: \(SettingsManager(defaults: settings.defaults).toolbarLayout.storedNames)")
        await pause(0.5)
        snap("t5-empty")
        settings.resetToolbarLayout()

        // View > Customize Toolbar… opens Settings on the Toolbar pane.
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        var clicked = false
        for top in NSApp.mainMenu?.items ?? [] {
            guard let menu = top.submenu else { continue }
            menu.update()
            let index = menu.items.firstIndex { $0.title.hasPrefix("Customize Toolbar") }
            if let index {
                menu.performActionForItem(at: index)
                clicked = true
            }
        }
        await pause(2)
        let settingsWindow = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.isVisible }
        log.append("customize menu item: found \(clicked), settings window \(settingsWindow != nil), pane \(SettingsNavigation.shared.pane)")
        if settingsWindow == nil {
            SettingsNavigation.shared.pane = .toolbar
        }
        snap("t6-settings", of: settingsWindow)
        settings.toolbarLayout.add(.zoomToFit)
        settings.toolbarLayout.move(.zoomToFit, by: -1)
        await pause(0.8)
        snap("t7-settings-changed", of: settingsWindow)
        snap("t8-window-changed")
        settings.resetToolbarLayout()
    }

    /// A voice with no sound that takes a fraction of a second per sentence,
    /// to walk a whole document in a test.
    private final class QuickSpeech: EPUBSpeechSynthesizing {
        var onEvent: ((EPUBSpeechEvent) -> Void)?
        private var token = 0

        func speak(_ text: String, language: String?) {
            token += 1
            let mine = token
            let firstWord = NSRange(location: 0, length: min(4, (text as NSString).length))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                guard let self, mine == self.token else { return }
                self.onEvent?(.willSpeak(firstWord))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                    guard let self, mine == self.token else { return }
                    self.onEvent?(.finished)
                }
            }
        }

        func pause() {}
        func resume() {}
        func stop() { token += 1 }
    }

    /// The fast fake voice, with a note of every sentence it was given.
    private final class RecordingSpeech: EPUBSpeechSynthesizing {
        var onEvent: ((EPUBSpeechEvent) -> Void)?
        var sentences: [String] = []
        /// Called with each sentence once its first word is painted.
        var onWord: ((String) -> Void)?
        private var token = 0

        func speak(_ text: String, language: String?) {
            token += 1
            let mine = token
            sentences.append(text)
            // The first word, as a voice would report it.
            let words = text as NSString
            var first = NSRange(location: 0, length: min(4, words.length))
            words.enumerateSubstrings(in: NSRange(location: 0, length: words.length), options: [.byWords, .substringNotRequired]) { _, range, _, stop in
                first = range
                stop.pointee = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                guard let self, mine == self.token else { return }
                self.onEvent?(.willSpeak(first))
                self.onWord?(text)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                    guard let self, mine == self.token else { return }
                    self.onEvent?(.finished)
                }
            }
        }

        func pause() {}
        func resume() {}
        func stop() { token += 1 }
    }

    /// PAGEFLOW_SNAPSHOT_MODE=science: what the voice gets from a scientific
    /// PDF, from PAGEFLOW_SNAPSHOT_PAGE on, and what the page then paints.
    private static func runScience(documentName: String, manager: TabManager) async {
        window?.setFrame(NSRect(x: 60, y: 60, width: 1100, height: 700), display: true)
        manager.openDocument(url: FileManager.default.temporaryDirectory.appendingPathComponent(documentName), isSecurityScoped: false)
        await pause(3)
        guard case .pdf(let runtime) = manager.activeRender, let document = runtime.pdfManager.document,
              let pdfView = find(StablePDFView.self, in: window?.contentView) else {
            log.append("no pdf runtime or view")
            return
        }
        let startPage = min(Int(ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_PAGE"] ?? "") ?? 0, document.pageCount - 1)
        let limit = Int(ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_SENTENCES"] ?? "") ?? 40
        runtime.pdfManager.goToPage(startPage)
        await pause(0.5)
        let reader = runtime.pdfManager.readAloud.reader
        let voice = RecordingSpeech()
        var painted: [String] = []
        voice.onWord = { _ in
            let marks = (pdfView.highlightedSelections ?? []).map { ($0.string ?? "").replacingOccurrences(of: "\n", with: "⏎") }
            painted.append("sentence '\(marks.first.map { String($0.prefix(60)) } ?? "none")' word '\(marks.count > 1 ? marks[1] : "none")'")
        }
        reader.makeSynthesizer = { voice }
        let began = Date()
        manager.toggleReadAloud()
        let startedIn = Date().timeIntervalSince(began)
        for _ in 0..<600 where reader.isActive && voice.sentences.count < limit { await pause(0.05) }
        if reader.isActive { manager.toggleReadAloud() }
        log.append(String(format: "from page \(startPage + 1): start took %.2f s, \(voice.sentences.count) sentences", startedIn))
        for (index, sentence) in voice.sentences.enumerated() {
            log.append("  \(index + 1). \(sentence.replacingOccurrences(of: "\n", with: "⏎").prefix(150))")
            if index < painted.count { log.append("       paints \(painted[index])") }
        }
        let odd = voice.sentences.filter { $0.range(of: ##"[A-Za-z][!"#$%&][a-z]|(?<![A-Za-z0-9])[!"#$%&][a-z]"##, options: .regularExpression) != nil }
        log.append("sentences with a symbol still in a word: \(odd.count)")
    }

    /// PAGEFLOW_SNAPSHOT_MODE=readaloud: Read Aloud on a PDF. The Mac's own
    /// voice at volume 0, then a fast fake voice through the whole document.
    private static func runReadAloud(documentName: String, manager: TabManager) async {
        func escaped(_ text: String) -> String { text.replacingOccurrences(of: "\n", with: "⏎") }
        window?.setFrame(NSRect(x: 60, y: 60, width: 1100, height: 700), display: true)
        manager.openDocument(url: FileManager.default.temporaryDirectory.appendingPathComponent(documentName), isSecurityScoped: false)
        await pause(3)
        guard case .pdf(let runtime) = manager.activeRender, let document = runtime.pdfManager.document,
              let page = document.page(at: 0), let pdfView = find(StablePDFView.self, in: window?.contentView) else {
            log.append("no pdf runtime or view")
            return
        }
        let readAloud = runtime.pdfManager.readAloud
        let reader = readAloud.reader
        let text = PDFSpokenText(page: page.string ?? "")
        log.append("pages \(document.pageCount)")
        log.append("page text:   \(escaped(String((page.string ?? "").prefix(330))))")
        log.append("voice text:  \(escaped(String(text.text.prefix(330))))")
        let installed = ReadAloudVoice.installed
        func pick(_ language: String?, chosen: String? = nil, preferred: [String] = ["en-GB"]) -> String {
            ReadAloudVoice.voice(for: language, chosen: chosen, system: ReadAloudVoice.systemVoiceIdentifier,
                                 preferredLanguages: preferred, installed: installed).map { "\($0.name) [\($0.language)] q\($0.quality.rawValue)" } ?? "nil (macOS default)"
        }
        log.append("voices: \(installed.count) installed without novelty, of \(AVSpeechSynthesisVoice.speechVoices().count); "
            + "above basic quality: \(installed.filter { $0.quality != .default }.map(\.name)); system \(ReadAloudVoice.systemVoiceIdentifier ?? "nil")")
        log.append("pick en: \(pick("en")); de: \(pick("de")); none: \(pick(nil)); "
            + "en with Daniel chosen: \(pick("en", chosen: "com.apple.voice.compact.en-GB.Daniel")); "
            + "de with Daniel chosen: \(pick("de", chosen: "com.apple.voice.compact.en-GB.Daniel")); "
            + "en with a missing voice chosen: \(pick("en", chosen: "com.apple.voice.premium.en-GB.Gone"))")
        log.append("labels: \(installed.filter { $0.language.hasPrefix("en") }.prefix(4).map(ReadAloudVoice.label))")

        func marks() -> String {
            (pdfView.highlightedSelections ?? []).map { "'\(escaped($0.string ?? ""))'" }.joined(separator: " | ")
        }
        func status(_ label: String) {
            log.append("\(label): state \(reader.state), page \(reader.spoken?.chapter ?? -1), marks \(marks())")
            flushLog()
        }

        // Whether a picture of the window shows painted selections at all.
        pdfView.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: page.bounds(for: .mediaBox).maxY)))
        await pause(0.5)
        if let probe = page.selection(for: ((page.string ?? "") as NSString).range(of: "A reader often marks")) {
            probe.color = .systemYellow
            pdfView.highlightedSelections = [probe]
            await pause(1)
            snap("r0-probe-highlighted")
            pdfView.highlightedSelections = nil
            pdfView.setCurrentSelection(probe, animate: false)
            await pause(1)
            snap("r0-probe-selected")
            pdfView.setCurrentSelection(nil, animate: false)
            log.append("probe: wantsLayer \(pdfView.wantsLayer), documentView \(pdfView.documentView.map { String(describing: type(of: $0)) } ?? "nil")")
        }

        // 1. The Mac's own voice, silent.
        reader.makeSynthesizer = {
            let speech = ReadAloudSpeech()
            speech.volume = 0
            return speech
        }
        manager.toggleReadAloud()
        await pause(2.5)
        status("real voice, 2.5 s")
        snap("r1-speaking")
        reader.togglePause()
        await pause(0.8)
        status("paused")
        await pause(1.2)
        status("still paused")
        snap("r1b-paused")
        reader.togglePause()
        await pause(2)
        status("resumed")
        manager.toggleReadAloud()
        await pause(0.5)
        status("stopped")

        // 2. A selection: it reads the selection and stops by itself.
        if let selection = page.selection(for: NSRange(location: 13, length: 60)) {
            pdfView.setCurrentSelection(selection, animate: false)
            runtime.annotationManager.selectionChanged()
            log.append("selected: '\(escaped(selection.string ?? ""))'")
            manager.toggleReadAloud()
            var heard: [String] = []
            for _ in 0..<150 where reader.isActive {
                if let sentence = pdfView.highlightedSelections?.first?.string, heard.last != sentence { heard.append(sentence) }
                await pause(0.1)
            }
            log.append("selection read: \(heard.map(escaped)), ended by itself \(!reader.isActive)")
            pdfView.setCurrentSelection(nil, animate: false)
            runtime.annotationManager.selectionChanged()
        }

        // A typical typeset PDF: how its lines become the voice's text.
        if let name = ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_EXTRA"],
           let typeset = PDFDocument(url: FileManager.default.temporaryDirectory.appendingPathComponent(name)),
           let sample = typeset.page(at: min(12, typeset.pageCount - 1)) {
            let raw = sample.string ?? ""
            log.append("typeset page text:  \(escaped(String(raw.prefix(900))))")
            log.append("typeset voice text: \(escaped(String(PDFSpokenText(page: raw).text.prefix(900))))")
        }

        // 3. A page with no words.
        let blank = PDFSpokenText(page: " \n \n")
        log.append("blank page has words: \(blank.hasWords)")

        // 4. A second tab with the fast fake voice: the whole document.
        manager.openDocument(url: FileManager.default.temporaryDirectory.appendingPathComponent("speak-copy.pdf"), isSecurityScoped: false)
        await pause(3)
        guard case .pdf(let second) = manager.activeRender, second.tabID != runtime.tabID,
              let secondView = find(StablePDFView.self, in: window?.contentView) else {
            log.append("no second tab")
            return
        }
        log.append("first tab's voice after the switch: \(reader.state)")
        let quick = second.pdfManager.readAloud.reader
        quick.makeSynthesizer = { QuickSpeech() }
        manager.toggleReadAloud()
        var sentences: [(Int, String)] = []
        var pagesShown: [Int] = []
        for _ in 0..<600 where quick.isActive {
            if let spoken = quick.spoken, let sentence = secondView.highlightedSelections?.first?.string,
               sentences.last?.1 != sentence || sentences.last?.0 != spoken.chapter {
                sentences.append((spoken.chapter, sentence))
                if pagesShown.last != second.pdfManager.currentPageIndex { pagesShown.append(second.pdfManager.currentPageIndex) }
            }
            await pause(0.02)
        }
        log.append("whole document: \(sentences.count) sentences, pages read \(Set(sentences.map(\.0)).sorted()), "
            + "pages shown \(pagesShown), ended by itself \(!quick.isActive), marks after '\(secondView.highlightedSelections?.count ?? 0)'")
        for (page, sentence) in sentences.prefix(9) { log.append("  p\(page): \(escaped(sentence))") }
        snap("r2-end")

        // 5. The reader scrolls away: the voice goes on and the view stays.
        second.pdfManager.goToPage(0)
        await pause(0.5)
        manager.toggleReadAloud()
        await pause(0.3)
        second.pdfManager.goToPage(1)
        await pause(1.0)
        log.append("scrolled away: voice on page \(quick.spoken?.chapter ?? -1), view on page \(second.pdfManager.currentPageIndex), state \(quick.state)")
        manager.toggleReadAloud()
    }

    /// PAGEFLOW_SNAPSHOT_MODE=voicemodel: voice models in the sandbox. Adds a
    /// model from an archive and from a folder, then reads a PDF with one at
    /// volume 0. PAGEFLOW_SNAPSHOT_EXTRA: "<archive>,<folder>" in the tmp folder.
    #if LOCAL_VOICE_MODELS
    /// Passes every sentence on, and notes the language it came with and the voice that then speaks.
    private final class VoiceSpy: EPUBSpeechSynthesizing {
        let speech = ReadAloudSpeech()
        var spoken: [String] = []
        var onEvent: ((EPUBSpeechEvent) -> Void)? {
            didSet { speech.onEvent = onEvent }
        }

        init() { speech.volume = 0 }

        func speak(_ text: String, language: String?) {
            let voice = ReadAloudVoice.modelVoice(for: language).map { "model \($0.voice.name)" }
                ?? "MAC \(ReadAloudVoice.voice(for: language)?.name ?? "default")"
            spoken.append("[\(language ?? "nil")] \(voice): \(text.prefix(40))")
            speech.speak(text, language: language)
        }

        func prepare(_ text: String, language: String?) { speech.prepare(text, language: language) }
        func pause() { speech.pause() }
        func resume() { speech.resume() }
        func stop() { speech.stop() }
    }
    #endif

    /// The voice the reader chose stays the voice: each page's language, the
    /// sentences the model cannot make, and a silent reading from a page of
    /// figure labels.
    private static func runVoicePick(documentName: String, manager: TabManager) async {
        #if LOCAL_VOICE_MODELS
        let tmp = FileManager.default.temporaryDirectory
        let store = VoiceModelStore.shared
        let settings = SettingsManager.shared
        for model in store.models { store.remove(model) }
        for source in (ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_EXTRA"] ?? "").split(separator: ",").map(String.init) {
            do { try await store.add(from: tmp.appendingPathComponent(source)) } catch { log.append("add \(source) failed: \(error.localizedDescription)") }
        }
        let chosen = ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_VOICE"] ?? "model:kokoro-multi-lang-v1_0#1"
        settings.readAloudVoiceIdentifier = chosen
        settings.readAloudSpeed = 1.5
        settings.readAloudSentencePause = 0.25
        defer {
            settings.readAloudVoiceIdentifier = nil
            settings.readAloudSpeed = 1
            settings.readAloudSentencePause = 0
            for model in store.models { store.remove(model) }
        }
        log.append("models \(store.models.map(\.id)), chosen \(chosen), found \(store.voice(withIdentifier: chosen).map { ReadAloudVoice.label(for: $0.voice) } ?? "none")")

        func pick(_ language: String?) -> String {
            ReadAloudVoice.modelVoice(for: language).map { "model \($0.voice.name)" } ?? "MAC \(ReadAloudVoice.voice(for: language)?.name ?? "default")"
        }
        log.append("pick for en: \(pick("en")); sv: \(pick("sv")); de: \(pick("de")); fr: \(pick("fr")); nil: \(pick(nil))")
        log.append("language of a few words: \(EPUBReadAloud.language(of: "1\n2\nLaser\nBeam\n3\nAerosol\nInlet") ?? "nil"); "
            + "german: \(EPUBReadAloud.language(of: "Der Sensor misst die Anzahl der Partikel in der Luft, und zwar mit einem Laser und einer Photodiode.") ?? "nil"); "
            + "empty: \(EPUBReadAloud.language(of: "") ?? "nil")")

        manager.openDocument(url: tmp.appendingPathComponent(documentName), isSecurityScoped: false)
        await pause(3)
        guard case .pdf(let runtime) = manager.activeRender, let document = runtime.pdfManager.document else {
            log.append("no pdf runtime")
            return
        }
        var line = "page languages:"
        var texts: [PDFSpokenText] = []
        for index in 0..<document.pageCount {
            let text = PDFSpokenText(page: document.page(at: index)?.string ?? "")
            texts.append(text)
            line += " \(index + 1) \(EPUBReadAloud.language(of: text.text as NSString) ?? "nil");"
        }
        log.append(line)
        flushLog()

        // A reading from the page the system took for Swedish: who speaks each sentence.
        let startPage = Int(ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_PAGE"] ?? "") ?? 6
        runtime.pdfManager.goToPage(min(startPage, document.pageCount - 1))
        await pause(0.5)
        let reader = runtime.pdfManager.readAloud.reader
        let spy = VoiceSpy()
        reader.makeSynthesizer = { spy }
        manager.toggleReadAloud()
        for _ in 0..<300 where reader.isActive { await pause(0.1) }
        log.append("read from page \(startPage + 1) for 30 s: state \(reader.state), \(spy.spoken.count) sentences, "
            + "\(spy.spoken.filter { $0.contains("MAC") }.count) for a Mac voice")
        for entry in spy.spoken { log.append("  " + entry) }
        if reader.isActive { manager.toggleReadAloud() }
        flushLog()

        // Every sentence of the document: the ones the model gives no sound for.
        guard ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_ALL"] == "1", let choice = store.voice(withIdentifier: chosen) else { return }
        var count = 0
        var silent: [String] = []
        let began = Date()
        for (index, text) in texts.enumerated() {
            let string = text.text as NSString
            var offset = 0
            while let range = EPUBReadAloud.sentence(in: string, from: offset) {
                offset = NSMaxRange(range)
                count += 1
                let sentence = EPUBReadAloud.speech(string.substring(with: range))
                let audio = await VoiceModelEngine.shared.generate(sentence, voice: choice.voice, in: choice.model, speed: 1.5)
                if (audio?.duration ?? 0) <= 0 { silent.append("page \(index + 1): \(sentence.prefix(60).debugDescription)") }
            }
            log.append(String(format: "page \(index + 1) done: \(count) sentences, \(silent.count) without sound, %.0f s", Date().timeIntervalSince(began)))
            flushLog()
        }
        for entry in silent { log.append("  no sound: " + entry) }
        #else
        log.append("built without LOCAL_VOICE_MODELS")
        #endif
    }

    private static func runVoiceModel(documentName: String, manager: TabManager) async {
        #if LOCAL_VOICE_MODELS
        let tmp = FileManager.default.temporaryDirectory
        let store = VoiceModelStore.shared
        let settings = SettingsManager.shared
        for model in store.models { store.remove(model) }
        settings.readAloudVoiceIdentifier = nil
        let sources = (ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_EXTRA"] ?? "").split(separator: ",").map(String.init)

        do {
            try await store.add(from: tmp.appendingPathComponent(documentName))
            log.append("a PDF was taken as a model")
        } catch {
            log.append("not a model: \(error.localizedDescription)")
        }
        for source in sources {
            let start = Date()
            do {
                try await store.add(from: tmp.appendingPathComponent(source))
                log.append(String(format: "added \(source) in %.1f s", Date().timeIntervalSince(start)))
            } catch {
                log.append("add \(source) failed: \(error.localizedDescription)")
            }
            flushLog()
        }
        for model in store.models {
            log.append("model \(model.id): \(model.title), \(model.kind), file \(model.modelFile), \(model.voices.count) voices, "
                + "languages \(Set(model.voices.map(\.language)).sorted()), "
                + ByteCountFormatter.string(fromByteCount: VoiceModelStore.size(of: model), countStyle: .file))
        }
        log.append("british voices: \(store.voices.filter { $0.language == "en-GB" }.map(ReadAloudVoice.label))")

        func pick(_ language: String?, chosen: String? = nil, preferred: [String] = ["en-GB", "de-CH"]) -> String {
            ReadAloudVoice.modelVoice(for: language, chosen: chosen, preferredLanguages: preferred, models: store.models)
                .map { "\($0.model.kind) \($0.voice.name) [\($0.voice.language)] #\($0.voice.speaker)" } ?? "nil (a Mac voice)"
        }
        let piper = store.models.first { $0.kind == .piper }?.voices.first?.id
        log.append("pick en (en-GB reader): \(pick("en")); en (en-US reader): \(pick("en", preferred: ["en-US"])); "
            + "fr: \(pick("fr")); de: \(pick("de")); none: \(pick(nil)); en with Piper chosen: \(pick("en", chosen: piper)); "
            + "fr with Piper chosen: \(pick("fr", chosen: piper)); en with the Mac's Daniel chosen: "
            + "\(pick("en", chosen: "com.apple.voice.compact.en-GB.Daniel")); en with a removed model chosen: \(pick("en", chosen: "model:gone#3"))")

        // The Settings pane with the models in it.
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        for top in NSApp.mainMenu?.items ?? [] {
            guard let menu = top.submenu else { continue }
            menu.update()
            if let index = menu.items.firstIndex(where: { $0.title.hasPrefix("Customize Toolbar") }) {
                menu.performActionForItem(at: index)
            }
        }
        await pause(1.5)
        SettingsNavigation.shared.pane = .readAloud
        await pause(1.5)
        let settingsWindow = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.isVisible }
        snap("v1-settings", of: settingsWindow)
        settingsWindow?.close()

        // The engine by itself: how long a sentence takes to make.
        let sentence = "Dr. Smith measured 3.5 volts at the first test point in 2024."
        for choice in [ReadAloudVoice.modelVoice(for: "en", chosen: nil, preferredLanguages: ["en-GB"], models: store.models),
                       ReadAloudVoice.modelVoice(for: "en", chosen: piper, preferredLanguages: ["en-GB"], models: store.models),
                       ReadAloudVoice.modelVoice(for: "fr", chosen: nil, preferredLanguages: ["en-GB"], models: store.models)].compactMap({ $0 }) {
            for round in 0..<2 {
                let start = Date()
                let audio = await VoiceModelEngine.shared.generate(sentence, voice: choice.voice, in: choice.model)
                log.append(String(format: "engine \(choice.model.kind) \(choice.voice.name) round \(round): %.2f s of sound in %.2f s",
                                  audio?.duration ?? -1, Date().timeIntervalSince(start)))
            }
            flushLog()
        }

        // Sentences: an abbreviation does not end one.
        let prose = "Dr. Smith measured 3.5 volts. Is that so? See Fig. 3 and Mr. J. Doe for details, e.g. the first. It was made by Acme Inc. in 1990. The end." as NSString
        var found: [String] = []
        var offset = 0
        while let range = EPUBReadAloud.sentence(in: prose, from: offset) {
            found.append(prose.substring(with: range))
            offset = NSMaxRange(range)
        }
        log.append("sentences: \(found)")

        // Speed: the model's own, and the Mac voice's rate for it.
        if let emma = ReadAloudVoice.modelVoice(for: "en", chosen: nil, preferredLanguages: ["en-GB"], models: store.models) {
            var line = "model speed:"
            for speed in SettingsManager.readAloudSpeeds {
                let audio = await VoiceModelEngine.shared.generate(sentence, voice: emma.voice, in: emma.model, speed: speed)
                line += String(format: " %.2fx -> %.2f s;", speed, audio?.duration ?? -1)
            }
            log.append(line)
        }
        log.append("mac rate: " + SettingsManager.readAloudSpeeds.map { String(format: "%.2fx -> %.3f", $0, ReadAloudVoice.macRate(forSpeed: $0)) }.joined(separator: "; ")
            + String(format: "; 0.3x -> %.2f; 5x -> %.2f", ReadAloudVoice.macRate(forSpeed: 0.3), ReadAloudVoice.macRate(forSpeed: 5)))
        settings.readAloudSpeed = Double(ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_SPEED"] ?? "") ?? 1
        settings.readAloudSentencePause = Double(ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_PAUSE"] ?? "") ?? 0
        log.append("reading at speed \(settings.readAloudSpeed), pause \(settings.readAloudSentencePause)")
        defer {
            settings.readAloudSpeed = 1
            settings.readAloudSentencePause = 0
        }

        // Read Aloud on a PDF with the model, silent.
        window?.setFrame(NSRect(x: 60, y: 60, width: 1100, height: 700), display: true)
        manager.openDocument(url: tmp.appendingPathComponent(documentName), isSecurityScoped: false)
        await pause(3)
        guard case .pdf(let runtime) = manager.activeRender, let pdfView = find(StablePDFView.self, in: window?.contentView) else {
            log.append("no pdf runtime or view")
            return
        }
        runtime.pdfManager.goToPage(0)
        let reader = runtime.pdfManager.readAloud.reader
        reader.makeSynthesizer = {
            let speech = ReadAloudSpeech()
            speech.volume = 0
            return speech
        }
        func marks() -> [String] { (pdfView.highlightedSelections ?? []).map { $0.string ?? "" } }
        let start = Date()
        manager.toggleReadAloud()
        var events: [String] = []
        var lastSentence = ""
        var words = Set<String>()
        var firstWordAt: TimeInterval?
        for _ in 0..<440 where reader.isActive {
            let now = marks()
            if let sentence = now.first, sentence != lastSentence {
                lastSentence = sentence
                events.append(String(format: "%.1f s: %@", Date().timeIntervalSince(start), String(sentence.prefix(46))))
            }
            if now.count > 1 {
                words.insert(now[1])
                if firstWordAt == nil { firstWordAt = Date().timeIntervalSince(start) }
            }
            await pause(0.05)
        }
        log.append(String(format: "read with the model: state \(reader.state), first word after %.1f s, \(words.count) different words painted",
                          firstWordAt ?? -1))
        for event in events { log.append("  " + event) }
        flushLog()

        reader.togglePause()
        await pause(0.6)
        let paused = marks()
        await pause(1.5)
        log.append("paused: state \(reader.state), marks the same after 1.5 s \(paused == marks())")
        reader.togglePause()
        await pause(2.5)
        log.append("resumed: state \(reader.state), marks moved \(paused != marks()); at pause \(paused.map { String($0.prefix(30)) }), now \(marks().map { String($0.prefix(30)) })")
        await pause(3)
        log.append("3 s later: state \(reader.state), marks \(marks().map { String($0.prefix(30)) })")
        manager.toggleReadAloud()
        await pause(0.5)
        log.append("stopped: state \(reader.state), marks \(marks().count)")

        // A pause with nothing playing (between two sentences), then a new sentence: it is spoken.
        let speech = ReadAloudSpeech()
        speech.volume = 0
        var heard: [String] = []
        speech.onEvent = { event in
            if case .finished = event { heard.append("finished") } else if heard.last != "word" { heard.append("word") }
        }
        speech.pause()
        speech.speak("Hello there.", language: "en")
        await pause(4)
        log.append("speak after a pause with nothing playing: \(heard)")
        speech.stop()

        // A model is removed while it is the chosen voice: the Mac's voice reads.
        settings.readAloudVoiceIdentifier = store.models.first { $0.kind == .kokoro }?.voices.first?.id
        for model in store.models { store.remove(model) }
        log.append("after removal: models \(store.models.count), pick en \(pick("en", chosen: settings.readAloudVoiceIdentifier)), "
            + "folder empty \(((try? FileManager.default.contentsOfDirectory(atPath: store.directory.path)) ?? []).isEmpty)")
        manager.toggleReadAloud()
        await pause(2.5)
        log.append("read with the Mac's voice after removal: state \(reader.state), marks \(marks().count)")
        manager.toggleReadAloud()
        settings.readAloudVoiceIdentifier = nil
        #else
        log.append("built without LOCAL_VOICE_MODELS")
        #endif
    }

    private static func run(documentName: String) async {
        try? FileManager.default.removeItem(at: output)
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        await pause(1.5)
        if ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_MODE"] == "voicemodel" {
            guard let manager = WindowRegistry.shared.anyTabManager() else {
                log.append("no tab manager")
                return
            }
            await runVoiceModel(documentName: documentName, manager: manager)
            return
        }
        if ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_MODE"] == "voicepick" {
            guard let manager = WindowRegistry.shared.anyTabManager() else {
                log.append("no tab manager")
                return
            }
            await runVoicePick(documentName: documentName, manager: manager)
            return
        }
        if ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_MODE"] == "science" {
            guard let manager = WindowRegistry.shared.anyTabManager() else {
                log.append("no tab manager")
                return
            }
            await runScience(documentName: documentName, manager: manager)
            return
        }
        if ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_MODE"] == "readaloud" {
            guard let manager = WindowRegistry.shared.anyTabManager() else {
                log.append("no tab manager")
                return
            }
            await runReadAloud(documentName: documentName, manager: manager)
            return
        }
        if ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_MODE"] == "toolbar" {
            guard let manager = WindowRegistry.shared.anyTabManager() else {
                log.append("no tab manager")
                return
            }
            await runToolbar(documentName: documentName, manager: manager)
            return
        }
        guard let manager = WindowRegistry.shared.anyTabManager() else {
            log.append("no tab manager")
            return
        }
        window?.setFrame(NSRect(x: 60, y: 60, width: 1280, height: 860), display: true)
        await pause(0.5)
        snap("0-empty")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(documentName)
        manager.openDocument(url: url, isSecurityScoped: false)
        await pause(3)
        snap("1-open")

        guard case .pdf(let runtime) = manager.activeRender,
              let document = runtime.pdfManager.document, let page = document.page(at: 0),
              let pdfView = find(StablePDFView.self, in: window?.contentView) else {
            log.append("no pdf runtime or view")
            return
        }
        log.append("highlights at load: \(runtime.commentManager.comments.count)")

        func highlight(location: Int, length: Int) async {
            guard let selection = page.selection(for: NSRange(location: location, length: length)) else {
                log.append("no selection at \(location)")
                return
            }
            pdfView.setCurrentSelection(selection, animate: false)
            runtime.annotationManager.selectionChanged()
            await pause(0.3)
            manager.addNoteToSelection()   // the Add Note button's action
            await pause(1)
        }

        await highlight(location: 40, length: 120)
        snap("2-highlighted")
        log.append("after highlight: comments \(runtime.commentManager.comments.count), editing \(runtime.commentManager.editingCommentID != nil), panel \(manager.showingComments)")

        // Type into the real editor, as the keyboard does.
        if let editor = find(CommentTextView.self, in: window?.contentView) {
            editor.insertText("First note. This passage explains the main idea.", replacementRange: editor.selectedRange())
            await pause(0.6)
            log.append("editor: frame \(editor.frame), container \(editor.textContainer?.size ?? .zero), "
                + "color \(String(describing: editor.textColor)), typing \(String(describing: editor.typingAttributes[.foregroundColor])), "
                + "appearance \(editor.effectiveAppearance.name.rawValue), text '\(editor.string.prefix(20))'")
        } else {
            log.append("editor: not found")
        }
        snap("3-typing")
        runtime.commentManager.stopEditing()
        await pause(0.6)
        snap("4-note-done")

        await highlight(location: 420, length: 90)
        if let id = runtime.commentManager.editingCommentID {
            runtime.commentManager.updateComment(id, text: "Second note.")
        }
        runtime.commentManager.stopEditing()
        await pause(0.6)
        snap("5-two-notes")

        await pinch(pdfView, runtime: runtime)
        await nativePinch(pdfView, manualFrom: 1, label: "manual from 2nd event, as the app does")
        await nativePinch(pdfView, manualFrom: 0, label: "manual from 1st event")
        await nativePinch(pdfView, manualFrom: 1, label: "full app path, slow", runtime: runtime)
        await nativePinch(pdfView, manualFrom: 1, label: "full app path, again", runtime: runtime)
        await fastPinch(pdfView, runtime: runtime, count: 40, amount: 0.01, label: "zoom in, 40 x 1%")
        await fastPinch(pdfView, runtime: runtime, count: 40, amount: -0.01, label: "zoom out, 40 x 1%")
        await fastPinch(pdfView, runtime: runtime, count: 80, amount: 0.004, label: "zoom in, 80 x 0.4%")
        await fastPinch(pdfView, runtime: runtime, count: 40, amount: 0.01, label: "admit once, 40 x 1%", admitEveryStep: false)
        await fastPinch(pdfView, runtime: runtime, count: 80, amount: -0.004, label: "admit once, out 80 x 0.4%", admitEveryStep: false)

        // The page drawn by PDFKit with its annotations, apart from the view.
        let render = page.thumbnail(of: CGSize(width: 918, height: 1188), for: .mediaBox)
        if let tiff = render.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
            try? rep.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("page-render.png"))
        }

        // Undo removes the second highlight and its card; Redo brings both back.
        runtime.undoManager.undo()
        await pause(0.5)
        log.append("after undo: comments \(runtime.commentManager.comments.count)")
        runtime.undoManager.redo()
        await pause(0.5)
        log.append("after redo: comments \(runtime.commentManager.comments.count), note kept \(runtime.commentManager.comments.contains { $0.text == "Second note." })")

        manager.showingOutline = true
        await pause(1)
        snap("6-with-sidebar")

        window?.setFrame(NSRect(x: 60, y: 60, width: 760, height: 700), display: true)
        await pause(1)
        snap("7-narrow")

        manager.showingOutline = false
        manager.showingComments = false
        await pause(1)
        snap("8-narrow-page-only")

        log.append("markdown:\n" + runtime.commentManager.notesMarkdown(title: runtime.pdfManager.documentTitle))

        // Another kind of document under the same fixed bar.
        if let extra = ProcessInfo.processInfo.environment["PAGEFLOW_SNAPSHOT_EXTRA"] {
            window?.setFrame(NSRect(x: 60, y: 60, width: 1100, height: 760), display: true)
            manager.openDocument(url: FileManager.default.temporaryDirectory.appendingPathComponent(extra), isSecurityScoped: false)
            await pause(3)
            snap("9-extra")
            manager.showingOutline = true
            await pause(1)
            snap("9-extra-sidebar")
        }
    }
}

#endif
