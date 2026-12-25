import SwiftUI
import AppKit
import ScreenCaptureKit
import GRDB
import Engine
import AppUI
import DesignSystem

// Fixture capture exists only for the capture pipeline (DowseUITests, canonical
// renders). It must never ship: Release builds compile it out entirely, and the
// launch-argument handling in DowseApp is wrapped the same way, so a Release binary
// ignores -fixtureMode and behaves as the normal app. DowseUITests verifies this.
#if DEBUG

/// Fixture capture mode (launch arguments):
///   -fixtureMode YES -fixtureScreen <name> -fixtureAppearance <dark|light> -fixtureOutputDir <path>
///
/// Seeds real fixture data in a temporary folder, presents one real window of the app,
/// captures it through ScreenCaptureKit (compositor-level: materials, vibrancy and sheets
/// render exactly as the user sees them), writes the PNG and exits. One screen per launch
/// keeps every capture deterministic; the UI test drives the matrix.
@MainActor
enum FixtureCapture {
    /// Keeps the "hold" window alive while it is open.
    @MainActor private static var heldWindow: NSWindow?


    /// CI debugging trail: every significant step and failure is appended to
    /// capture-log.txt in the output directory, since fixture-mode stderr is not
    /// always collectable when the app is launched via LaunchServices.
    nonisolated static func log(_ message: String, to configuration: Configuration?) {
        let line = "\(message)\n"
        FileHandle.standardOutput.write(Data(line.utf8))
        guard let configuration else {
            return
        }
        let url = configuration.outputDirectory.appendingPathComponent("capture-log.txt")
        try? FileManager.default.createDirectory(at: configuration.outputDirectory, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    struct Configuration {
        var screen: String
        var appearance: NSAppearance.Name
        var outputDirectory: URL
        /// ScreenCaptureKit captures are compositor-true (materials, vibrancy) but
        /// require Screen Capture permission, and macOS re-prompts for every ad-hoc
        /// rebuild because the cdhash changes. SCK is therefore opt-in: the default
        /// engine renders the real window's own view hierarchy, which needs no
        /// permission, never prompts and works identically on CI. Pass
        /// `-fixtureCaptureEngine sck` to regenerate canonical renders locally.
        var useScreenCaptureKit: Bool = false
    }

    static func configuration(from arguments: [String]) -> Configuration? {
        guard arguments.contains("-fixtureMode") else {
            return nil
        }
        func value(for key: String) -> String? {
            guard let index = arguments.firstIndex(of: key), arguments.indices.contains(index + 1) else {
                return nil
            }
            return arguments[index + 1]
        }
        guard let screen = value(for: "-fixtureScreen"),
              let outputPath = value(for: "-fixtureOutputDir") else {
            return nil
        }
        let appearance: NSAppearance.Name = value(for: "-fixtureAppearance") == "light" ? .aqua : .darkAqua
        return Configuration(
            screen: screen,
            appearance: appearance,
            outputDirectory: URL(fileURLWithPath: outputPath, isDirectory: true),
            useScreenCaptureKit: value(for: "-fixtureCaptureEngine") == "sck"
        )
    }

    // MARK: - Entry point

    /// A single launch captures the whole matrix: every screen in both appearances.
    /// Appearance is forced per window (`window.appearance`), which SwiftUI hosting
    /// views and materials honour, so one process can produce light and dark captures.
    /// One launch matters because XCTest pays a large per-launch cost waiting for the
    /// app to idle; ten separate launches made the CI pipeline slow and flaky.
    static func run(configuration: Configuration, state: DowseAppState) async {
        do {
            let fixture = try FixtureData(state: state)
            try fixture.seed()

            // "hold" keeps the real window open on the made-up files, for clicking through by hand.
            // "hold-search", "hold-ask" and "hold-library" open it on that page, for pictures.
            if configuration.screen.hasPrefix("hold") {
                try state.database.setSetting("1", forKey: "hasCompletedFirstRun")
                try await fixture.seedDocuments()
                NSApp.appearance = NSAppearance(named: configuration.appearance)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740),
                                      styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                      backing: .buffered, defer: false)
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.isReleasedWhenClosed = false
                let page: DowseMainWindow = switch configuration.screen {
                case "hold-search":
                    DowseMainWindow(state: state, selection: .search, searchPage: SearchPageView(state: state, query: "lease renewal"))
                case "hold-ask":
                    DowseMainWindow(state: state, selection: .search,
                                    searchPage: SearchPageView(state: state, query: "What is the monthly rent for the lease?", askNow: true))
                case "hold-coming-up": DowseMainWindow(state: state, selection: .comingUp)
                case "hold-library": DowseMainWindow(state: state, selection: .library)
                default: DowseMainWindow(state: state)
                }
                window.contentViewController = NSHostingController(rootView: page)
                window.setContentSize(NSSize(width: 1120, height: 740))
                window.center()
                heldWindow = window
                NSApp.unhide(nil)
                window.orderFrontRegardless()
                // Pictures look best with the window in front.
                NSApp.activate()
                NSApp.windows.filter { $0 !== window && $0.frame.width > 400 }.forEach { $0.orderOut(nil) }
                log("holding", to: configuration)
                return
            }

            let appearances: [(suffix: String, name: NSAppearance.Name)] =
                ["all", "states"].contains(configuration.screen)
                    ? [("dark", .darkAqua), ("light", .aqua)]
                    : [(configuration.appearance == .aqua ? "light" : "dark", configuration.appearance)]
            let canonical = ["command-bar", "main-window", "undo-sheet", "first-run", "settings"]
            let states = ["bar-states", "window-states", "keyboard-check"]
            let screens = configuration.screen == "all" ? canonical : configuration.screen == "states" ? states : [configuration.screen]
            if !Set(screens).isDisjoint(with: states) { try await fixture.seedDocuments() }

            for (suffix, appearanceName) in appearances {
                let appearance = NSAppearance(named: appearanceName)
                NSApp.appearance = appearance
                for screen in screens {
                    log("starting \(screen)-\(suffix)", to: configuration)
                    do {
                        try await capture(screen: screen, fixture: fixture, configuration: configuration, suffix: suffix, appearance: appearance, measureWarmOpen: suffix == "dark")
                    } catch {
                        log("capture \(screen)-\(suffix) failed: \(error)", to: configuration)
                    }
                }
            }
        } catch {
            log("fixture capture failed: \(error)", to: configuration)
        }
        log("fixture run complete", to: configuration)
        exit(0)
    }

    private static func capture(screen: String, fixture: FixtureData, configuration: Configuration, suffix: String, appearance: NSAppearance?, measureWarmOpen: Bool = true) async throws {
        switch screen {
        case "command-bar":
            try await captureCommandBar(fixture: fixture, configuration: configuration, suffix: suffix, appearance: appearance, measureWarmOpen: measureWarmOpen)
        case "main-window":
            try await captureMainWindow(configuration: configuration, suffix: suffix, appearance: appearance)
        case "undo-sheet":
            try await captureUndoSheet(fixture: fixture, configuration: configuration, suffix: suffix, appearance: appearance)
        case "first-run":
            try await captureWindow(
                rootView: FirstRunView(
                    step: .constant(2),
                    folders: .constant(fixture.firstRunFolders),
                    semanticSearchEnabled: .constant(true),
                    hotkeyDisplay: "⌥Space",
                    hotkeyConflict: nil,
                    onAddFolder: {}, onCheckAccess: {}, onChangeHotkey: {}, onFinish: {}
                ).frame(width: 520, height: 480),
                size: NSSize(width: 520, height: 480),
                named: "first-run-\(suffix)",
                configuration: configuration,
                appearance: appearance
            )
        case "settings":
            fixture.state.loadNetworkLog()
            try await captureWindow(
                rootView: SettingsNetworkView(
                    networkEnabled: .constant(false),
                    entries: fixture.networkLogEntries
                ).frame(width: 640, height: 420),
                size: NSSize(width: 640, height: 420),
                named: "settings-network-\(suffix)",
                configuration: configuration,
                appearance: appearance
            )
        case "bar-states":
            try await captureBarStates(fixture: fixture, configuration: configuration, suffix: suffix, appearance: appearance)
        case "window-states":
            for section in SidebarItem.allCases {
                try await captureWindow(
                    rootView: DowseMainWindow(state: fixture.state, selection: section),
                    size: NSSize(width: 1000, height: 640),
                    named: "window-\(section.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))-\(suffix)",
                    configuration: configuration,
                    appearance: appearance
                )
            }
            // The states that matter most inside a page, and the smallest window size allowed.
            let extras: [(String, AnyView, NSSize)] = [
                ("search-results", AnyView(SearchPageView(state: fixture.state, query: "lease renewal")), NSSize(width: 860, height: 640)),
                ("search-answer", AnyView(SearchPageView(state: fixture.state, query: "What is the monthly rent for the lease?", askNow: true)), NSSize(width: 860, height: 640)),
                ("search-empty", AnyView(SearchPageView(state: fixture.state, query: "zebra crossing permit")), NSSize(width: 860, height: 640)),
                ("cleanup-files", AnyView(LiveCleanupView(state: fixture.state, openGroup: .duplicates)), NSSize(width: 860, height: 640)),
                ("home-small", AnyView(DowseMainWindow(state: fixture.state, selection: .home)), NSSize(width: 900, height: 560)),
                ("coming-up-small", AnyView(DowseMainWindow(state: fixture.state, selection: .comingUp)), NSSize(width: 900, height: 560)),
                ("library-small", AnyView(DowseMainWindow(state: fixture.state, selection: .library)), NSSize(width: 900, height: 560))
            ]
            for (name, view, size) in extras {
                try await captureWindow(rootView: view.frame(width: size.width, height: size.height), size: size,
                                        named: "window-\(name)-\(suffix)", configuration: configuration, appearance: appearance)
            }
        case "keyboard-check":
            if suffix == "dark" { try await checkKeyboard(fixture: fixture, configuration: configuration) }
        default:
            FileHandle.standardError.write(Data("unknown fixture screen\n".utf8))
        }
    }

    // MARK: - Screens

    private static func captureCommandBar(fixture: FixtureData, configuration: Configuration, suffix: String, appearance: NSAppearance?, measureWarmOpen: Bool) async throws {
        let state = fixture.state
        state.query = "receipt"
        state.search()

        let controller = CommandBarController()
        controller.present {
            CommandBarContainerView(host: CommandBarHost(state: state))
        }
        try await settle()

        // Measure warm open: dismiss, then re-present 10 times, timing from the present
        // call to the animation-completed callback. Median goes into warm-open.txt.
        // Only measured once per launch (the dark run) since the number is appearance-independent.
        if measureWarmOpen {
            controller.dismiss()
            try await pause(0.4)
            var samples: [Double] = []
            for _ in 0..<10 {
                var elapsed = -1.0
                let start = CFAbsoluteTimeGetCurrent()
                controller.onPresented = {
                    elapsed = CFAbsoluteTimeGetCurrent() - start
                }
                controller.present {
                    CommandBarContainerView(host: CommandBarHost(state: state))
                }
                try await pause(0.45)
                if elapsed >= 0 {
                    samples.append(elapsed)
                }
                controller.dismiss()
                try await pause(0.25)
            }
            if !samples.isEmpty {
                samples.sort()
                let median = samples[samples.count / 2]
                let text = "warm-open median: \(String(format: "%.0f", median * 1000)) ms over \(samples.count) samples\n"
                try text.write(to: configuration.outputDirectory.appendingPathComponent("warm-open.txt"), atomically: true, encoding: .utf8)
            }
        }

        // Final presentation is the one we capture.
        controller.present {
            CommandBarContainerView(host: CommandBarHost(state: state))
        }
        if let panel = controller.panel {
            panel.appearance = appearance
        }
        try await settle()
        if let panel = controller.panel {
            try await capture(window: panel, named: "command-bar-\(suffix)", configuration: configuration)
        }

        // The action panel is a view, captured inside a real material window.
        try await captureWindow(
            rootView: ActionPanelView(items: ActionPanelItem.standard, filter: "", onSelect: { _ in })
                .padding(.vertical, 6),
            size: NSSize(width: 300, height: 268),
            named: "action-panel-\(suffix)",
            configuration: configuration,
            materialBackground: true,
            appearance: appearance
        )
    }

    /// Captures must not depend on this Mac's battery: indexing pauses below 20%.
    nonisolated static let steadyPower = ThrottleProbe(
        readBatteryLevel: { 100 }, readOnBattery: { false }, readLowPowerMode: { false },
        readThermalState: { .nominal }, readLidClosed: { false }, readNetworkCostly: { false }
    )

    /// Every state of the Command Bar, reached through the same calls typing would make.
    private static func captureBarStates(fixture: FixtureData, configuration: Configuration, suffix: String, appearance: NSAppearance?) async throws {
        let state = fixture.state
        func shoot(_ name: String, wide: Bool = false) async throws {
            let size = NSSize(width: wide ? 1100 : 760, height: 500)
            try await captureWindow(
                rootView: CommandBarContainerView(host: CommandBarHost(state: state)).frame(width: size.width, height: size.height),
                size: size, named: "bar-\(name)-\(suffix)", configuration: configuration, appearance: appearance
            )
        }
        func type(_ text: String) async throws {
            state.query = text
            state.search()
            try await pause(1.2)
        }
        state.showPreview = false
        try await type("")
        try await shoot("recent")
        try await type("lease renewal")
        try await shoot("answer")
        state.showPreview = true
        try await shoot("preview", wide: true)
        state.showPreview = false
        try await type("passport expiry")
        try await shoot("hidden-answer")
        try await type("recipt may")
        try await shoot("no-results")
        try await type("kind:pdf in:\"Lease 2027.pdf\" rent")
        try await shoot("filters")

        for (name, question) in [
            ("ask-empty", nil), ("ask-answer", "when is the lease renewal notice due"),
            ("ask-conflict", "what is the dentist appointment date"), ("ask-none", "who won the 1998 chess final")
        ] {
            try await type("? " + (question ?? ""))
            if question != nil {
                state.runAsk()
                for _ in 0..<60 where state.askIsLoading { try await pause(0.5) }
            }
            try await shoot(name)
        }

        try await type("receipt")
        try await type("> ")
        try await shoot("do-intro")
        try await type("receipt")
        try await type("> prefix with 2026-")
        state.buildChorePreview()
        try await pause(1.5)
        if let rows = state.doEditor?.rows, rows.count > 1 {
            state.doEditor?.updateProposedName(id: rows[1].id, newName: rows[0].proposedName)
        }
        try await shoot("do-conflict")
        try await type("receipt")
        try await type("> zip as Receipts")
        state.buildChorePreview()
        try await pause(1.5)
        try await shoot("do-zip")
        try await type("")
    }

    /// Sends real key events to the real panel and logs what happened. Covers the parts of
    /// the Command Bar that only exist at the AppKit boundary: focus, caret and shortcuts.
    private static func checkKeyboard(fixture: FixtureData, configuration: Configuration) async throws {
        let state = fixture.state
        state.query = ""
        state.search()
        let controller = CommandBarController()
        controller.present { CommandBarContainerView(host: CommandBarHost(state: state), onResize: { controller.resize(wide: $0) }) }
        NSApp.activate(ignoringOtherApps: true)
        try await pause(1.5)
        guard let panel = controller.panel else { return }
        func key(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = []) async throws {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
                ) { NSApp.sendEvent(event) }
            }
            try await pause(0.25)
        }
        func expect(_ name: String, _ condition: Bool) {
            log("\(condition ? "PASS" : "FAIL") \(name) [query=\(state.query) selection=\(state.selection) preview=\(state.showPreview)]", to: configuration)
        }
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!), right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        try await key(down, code: 125, flags: [.numericPad, .function])
        expect("down arrow moves through recent files", state.selection == 1)
        for letter in "receipt" { try await key(String(letter), code: 0) }
        try await pause(0.8)
        expect("typing searches", state.query == "receipt" && !state.results.isEmpty)
        try await key(down, code: 125, flags: [.numericPad, .function])
        expect("down arrow moves through results", state.selection == 1 && state.userMovedSelection)
        try await key(left, code: 123, flags: [.numericPad, .function])
        try await key(right, code: 124, flags: [.numericPad, .function])
        expect("right arrow inside text only moves the caret", !state.showPreview)
        try await key(right, code: 124, flags: [.numericPad, .function])
        expect("right arrow at the end opens the preview", state.showPreview)
        state.showPreview = false
        state.query = ""
        state.search()
        try await pause(0.5)
        for letter in "? due" { try await key(String(letter), code: 0) }
        expect("switching to Ask keeps focus and text", state.query == "? due")
        controller.dismiss()
        state.query = ""
        state.search()
    }

    private static func captureMainWindow(configuration: Configuration, suffix: String, appearance: NSAppearance?) async throws {
        try await pause(1.0)
        guard let window = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.frame.width > 400 }) else {
            FileHandle.standardError.write(Data("no main window found\n".utf8))
            return
        }
        window.appearance = appearance
        window.setContentSize(NSSize(width: 1000, height: 620))
        window.center()
        try await settle()
        try await capture(window: window, named: "main-window-\(suffix)", configuration: configuration)
    }

    private static func captureUndoSheet(fixture: FixtureData, configuration: Configuration, suffix: String, appearance: NSAppearance?) async throws {
        // A real attached sheet: the parent is the running main window, the sheet content
        // is the production UndoSheetView fed by the fixture's real ledger batch.
        guard let parent = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else {
            FileHandle.standardError.write(Data("no parent window for sheet\n".utf8))
            return
        }
        parent.appearance = appearance
        parent.setContentSize(NSSize(width: 1000, height: 620))
        parent.center()

        let rows = try fixture.undoRows()
        let sheetView = UndoSheetView(
            batchName: fixture.batchName,
            summaryLine: fixture.summaryLine(for: rows),
            rows: rows,
            choices: .constant([:]),
            onCancel: {}, onUndo: {}
        )
        let hosting = NSHostingController(rootView: sheetView)
        let sheet = NSWindow(contentViewController: hosting)
        sheet.styleMask = [.titled]
        sheet.titleVisibility = .hidden
        parent.beginSheet(sheet) { _ in }
        try await settle()
        if configuration.useScreenCaptureKit {
            // Compositor capture of the parent includes the attached sheet exactly as
            // the user sees it; fall back to the sheet alone if that fails.
            do {
                try await capture(window: parent, named: "undo-sheet-\(suffix)", configuration: configuration)
            } catch {
                log("parent capture failed, capturing sheet window directly", to: configuration)
                try await capture(window: sheet, named: "undo-sheet-\(suffix)", configuration: configuration)
            }
        } else {
            // View rendering cannot see attached sheets (they are separate windows),
            // so the sheet itself is the capture subject. The sheet is real and
            // attached — only the composited presentation is lost.
            try await capture(window: sheet, named: "undo-sheet-\(suffix)", configuration: configuration)
        }
        parent.endSheet(sheet)
    }

    // MARK: - Capture plumbing

    private static func captureWindow<Content: View>(
        rootView: Content,
        size: NSSize,
        named: String,
        configuration: Configuration,
        materialBackground: Bool = false,
        appearance: NSAppearance? = nil
    ) async throws {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        if materialBackground {
            window.backgroundColor = .clear
            window.isOpaque = false
        }
        window.contentView = NSHostingView(rootView: rootView)
        window.appearance = appearance
        window.center()
        window.orderFront(nil)
        // Pages load their files and thumbnails after they appear.
        if named.hasPrefix("window-") { try await pause(1.5) }
        try await settle()
        try await capture(window: window, named: named, configuration: configuration)
        window.orderOut(nil)
    }

    private static func capture(window: NSWindow, named: String, configuration: Configuration) async throws {
        // Both the shareable-content listing and the capture itself fail transiently
        // (-3811, missing windows) while the window server settles, so the whole
        // lookup-and-capture sequence is retried with growing backoff. Two structural
        // cases shortcut the retry loop: a timeout means Screen Capture permission is
        // denied (TCC denial leaves SCK completion handlers permanently unfired), in
        // which case every later capture in this run is denied too; and when captures
        // are impossible the fallback renders the real on-screen window's own view
        // hierarchy — layout, sheets and split views are genuine, only compositor-level
        // material blending is approximated.
        var image: CGImage?
        var lastError: Error?
        if configuration.useScreenCaptureKit && !screenCaptureDenied {
            for attempt in 0..<8 {
                do {
                    if attempt > 0 {
                        try await pause(0.6 + Double(attempt) * 0.5)
                        window.orderFront(nil)
                    }
                    let content = try await withTimeout(5) {
                        SendableBox(try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false))
                    }.value
                    guard let scWindow = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
                        lastError = NSError(domain: "FixtureCapture", code: 2, userInfo: [
                            NSLocalizedDescriptionKey: "window not shareable for \(named)"
                        ])
                        continue
                    }
                    let filter = SCContentFilter(desktopIndependentWindow: scWindow)
                    let streamConfiguration = SCStreamConfiguration()
                    streamConfiguration.width = Int(scWindow.frame.width * 2)
                    streamConfiguration.height = Int(scWindow.frame.height * 2)
                    streamConfiguration.showsCursor = false
                    let filterBox = SendableBox(filter)
                    let configurationBox = SendableBox(streamConfiguration)
                    image = try await withTimeout(5) {
                        SendableBox(try await SCScreenshotManager.captureImage(contentFilter: filterBox.value, configuration: configurationBox.value))
                    }.value
                    lastError = nil
                    break
                } catch {
                    lastError = error
                    if (error as NSError).code == 3 {
                        screenCaptureDenied = true
                        log("screen capture permission denied — falling back to view rendering for this run", to: configuration)
                        break
                    }
                }
            }
        }
        if image == nil, let fallback = renderWindowView(window) {
            log("\(named): using view-rendered capture (materials approximated)", to: configuration)
            writePNG(fallback, named: named, configuration: configuration)
            return
        }
        guard let image else {
            throw lastError ?? NSError(domain: "FixtureCapture", code: 1)
        }
        let bitmap = NSBitmapImageRep(cgImage: image)
        writePNG(bitmap, named: named, configuration: configuration)
    }

    private static var screenCaptureDenied = false

    /// Renders the window's real content view hierarchy into a bitmap. Everything
    /// structural — split view columns, rows, attached sheet contents, labels — is
    /// exactly what is on screen; NSVisualEffectView material blending is compositor
    /// work and renders as its flat base colour here.
    private static func renderWindowView(_ window: NSWindow) -> NSBitmapImageRep? {
        guard let view = window.contentView else {
            return nil
        }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private static func writePNG(_ bitmap: NSBitmapImageRep, named: String, configuration: Configuration) {
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            return
        }
        try? FileManager.default.createDirectory(at: configuration.outputDirectory, withIntermediateDirectories: true)
        try? png.write(to: configuration.outputDirectory.appendingPathComponent("\(named).png"))
        log("captured \(named)", to: configuration)
    }

    /// ScreenCaptureKit's types predate strict concurrency annotations; the box
    /// carries them across the timeout task group without tripping Sendable checks.
    private struct SendableBox<T>: @unchecked Sendable {
        let value: T
        init(_ value: T) {
            self.value = value
        }
    }

    /// ScreenCaptureKit's completion handlers may never fire at all when TCC denies
    /// access (no error, no result), which would hang the fixture run forever. Race
    /// every SCK call against a timeout so a denied capture fails fast and the matrix
    /// still completes its remaining windows.
    private static func withTimeout<T: Sendable>(_ seconds: Double, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw NSError(domain: "FixtureCapture", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "capture timed out — Screen Capture permission is likely denied for this process"
                ])
            }
            let result = try await group.next()
            group.cancelAll()
            guard let result else {
                throw NSError(domain: "FixtureCapture", code: 4)
            }
            return result
        }
    }

    /// Give the window server and SwiftUI enough run-loop time to layout and composite.
    private static func settle() async throws {
        try await pause(1.2)
    }

    private static func pause(_ seconds: Double) async throws {
        // Main-actor sleep yields the run loop, so layout and window-server
        // round-trips complete on their own.
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

// MARK: - Fixture data

@MainActor
final class FixtureData {
    let state: DowseAppState
    let root: URL
    var batchID: UUID?
    let batchName = "Move receipts to Finance"

    init(state: DowseAppState) throws {
        self.state = state
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dowse-fixture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Seeds real files on disk plus index rows and one ledger batch with a conflict.
    func seed() throws {
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let finance = root.appendingPathComponent("Finance", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: finance, withIntermediateDirectories: true)

        let names = [
            "receipt-march-2026.pdf",
            "receipts-2025.zip",
            "receipt-april.pdf",
            "receipt-may.pdf",
            "notes.txt",
            "photo-scan.jpg"
        ]
        for name in names {
            try Data("fixture content for \(name)".utf8).write(to: downloads.appendingPathComponent(name))
        }
        let store = FileIdentityStore(database: state.database)
        _ = try store.registerFiles(at: names.map { downloads.appendingPathComponent($0) })

        // A real move batch so History and the undo sheet have production data.
        let movedNames = ["receipt-january.pdf", "receipt-february.pdf", "invoice-october.pdf", "tax-summary.pdf"]
        var plans: [MovePlan] = []
        for name in movedNames {
            let source = downloads.appendingPathComponent(name)
            try Data("fixture \(name)".utf8).write(to: source)
            plans.append(MovePlan(source: source, destination: finance.appendingPathComponent(name)))
        }
        batchID = try state.ledger.executeMoves(plans, intentDescription: batchName)

        // One conflict: a new file now occupies invoice-october's original path (name taken),
        // and one file was edited since the move (content drift is move-agnostic here).
        try Data("a newer file with the same name".utf8)
            .write(to: downloads.appendingPathComponent("invoice-october.pdf"))

        state.refreshStatus()
    }

    /// Realistic documents for the state captures, indexed through the normal pipeline.
    /// All names, dates and amounts are invented.
    func seedDocuments() async throws {
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let filler = "This page sets out the general terms that apply to the home and its shared areas."
        try Self.writePDF([
            "Lease agreement for 14 Harbour Street.\nMonthly rent is $1,450.00, paid on the first of the month.", filler, filler,
            "Lease renewal notice is due by 31 January 2027.\nSend it in writing to the building office.",
            "The lease ends on 30 April 2027 unless a renewal is agreed."
        ], to: documents.appendingPathComponent("Lease 2027.pdf"))
        try Self.writePDF(["Sample travel passport.\nExpiry date: 14 March 2031."], to: downloads.appendingPathComponent("Sample passport.pdf"))
        try Self.writePDF(["City Dental receipt\nTotal paid $84.00 on 3 May 2026."], to: downloads.appendingPathComponent("City Dental receipt.pdf"))
        try Self.writePDF(["Harbour Air booking\nBooking reference REF-7K2M9 for 12 June 2026."], to: downloads.appendingPathComponent("Harbour Air ticket.pdf"))
        // Dates close to today, so Home and Coming Up always have something due.
        func inDays(_ days: Int) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_GB")
            formatter.dateFormat = "d MMMM yyyy"
            return formatter.string(from: Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date())
        }
        try Self.writePDF(["Northwind Electricity\nAccount for 14 Harbour Street.\nPayment is due by \(inDays(4)).\nAmount to pay is $62.10."],
                          to: downloads.appendingPathComponent("Electricity bill.pdf"))
        try Self.writePDF(["Car insurance\nYour policy renews on \(inDays(25)).\nNo action is needed to continue."],
                          to: documents.appendingPathComponent("Car insurance.pdf"))
        let archive = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        for name in ["Holiday photos.zip", "Holiday photos copy.zip"] { try archive.write(to: downloads.appendingPathComponent(name)) }
        let texts: [(URL, String)] = [
            (documents.appendingPathComponent("Dentist letter.txt"), "Your dentist appointment date is 12 February 2027 at 09:30."),
            (documents.appendingPathComponent("Calendar notes.txt"), "Dentist appointment date moved to 19 February 2027."),
            (documents.appendingPathComponent("Trip plan.md"), "# Trip plan\nHotel near the harbour, two nights."),
            (documents.appendingPathComponent("Trip plan copy.md"), "# Trip plan\nHotel near the harbour, two nights."),
            (downloads.appendingPathComponent("Trip plan.md"), "# Trip plan\nHotel near the harbour, two nights.")
        ]
        for (url, text) in texts { try Data(text.utf8).write(to: url) }
        for folder in [downloads, documents] {
            for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                state.indexSingleFile(url: url)
            }
        }
        for name in ["Trips", "Home"] {
            let rule = CompiledRule(name: "Move PDF files from Downloads → \(name)", sourceFolderContains: "Downloads", fileExtension: "pdf",
                                    destinationPath: root.appendingPathComponent(name).path)
            savedRules.append(rule)
        }
        try state.database.setSetting(String(decoding: try JSONEncoder().encode(savedRules), as: UTF8.self), forKey: "savedRulesJSON")
        // Files that have been around for a while, so suggestions and Clean Up have something to show.
        let shot = downloads.appendingPathComponent("Screenshot 2026-05-03 at 10.12.44.png")
        let picture = NSImage(size: NSSize(width: 960, height: 600), flipped: false) { rect in
            NSGradient(starting: .systemOrange, ending: .systemIndigo)?.draw(in: rect, angle: 60)
            return true
        }
        let png = picture.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        try (png ?? Data("fixture screenshot".utf8)).write(to: shot)
        state.indexSingleFile(url: shot)
        try state.database.write { db in
            let old = Date().timeIntervalSince1970 - 150 * 86_400
            try db.execute(sql: "UPDATE files SET created_at = ?, added_at = ? WHERE current_path LIKE '%/Downloads/%'", arguments: [old, old])
            try db.execute(sql: "UPDATE files SET modified_at = ? WHERE file_name LIKE 'Screenshot%'", arguments: [old])
            try db.execute(sql: "UPDATE files SET sha256 = 'fixture-holiday' WHERE file_name LIKE 'Holiday photos%'")
        }
        try await Task.sleep(for: .seconds(6))
        state.toastMessage = nil
        state.refreshInboxCount()
    }

    private var savedRules: [CompiledRule] = []

    private static func writePDF(_ pages: [String], to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 420, height: 560)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        for page in pages {
            context.beginPDFPage(nil)
            let text = NSAttributedString(string: page, attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black])
            let frame = CTFramesetterCreateFrame(
                CTFramesetterCreateWithAttributedString(text), CFRange(), CGPath(rect: box.insetBy(dx: 40, dy: 50), transform: nil), nil
            )
            CTFrameDraw(frame, context)
            // Grey bars stand in for the rest of the text, so the page looks like a page.
            context.setFillColor(CGColor(gray: 0.87, alpha: 1))
            for row in 0..<16 {
                let width: CGFloat = row % 5 == 4 ? 190 : 340 - CGFloat(row * 37 % 50)
                context.fill(CGRect(x: 40, y: 380 - CGFloat(row) * 20, width: width, height: 6))
            }
            context.endPDFPage()
        }
        context.closePDF()
    }

    /// Real undo rows derived from the engine's planUndo.
    func undoRows() throws -> [UndoRow] {
        guard let batchID else {
            return []
        }
        let plan = try state.ledger.planUndo(batchID: batchID)
        return plan.entries.map { entry in
            UndoRow(
                id: entry.entryID,
                fileName: (entry.sourcePath as NSString).lastPathComponent,
                summary: entry.sourcePath,
                status: status(for: entry.status)
            )
        }
    }

    func summaryLine(for rows: [UndoRow]) -> String {
        let ready = rows.filter { $0.status == .ready }.count
        let conflicts = rows.count - ready
        if conflicts == 0 {
            return "\(DesignSystem.countString(ready, singular: "file")) go\(ready == 1 ? "es" : "") straight back."
        }
        return "\(DesignSystem.countString(ready, singular: "file")) go\(ready == 1 ? "es" : "") straight back. \(DesignSystem.countString(conflicts, singular: "file")) changed since, so choose for each."
    }

    private func status(for analysis: UndoEntryStatus) -> UndoRowStatus {
        switch analysis {
        case .ready: return .ready
        case .conflict(.nameTaken): return .nameTaken
        case .conflict(.editedSince): return .editedSince
        case .unavailable(let reason): return .unavailable(reason: reason)
        }
    }

    var firstRunFolders: [FirstRunFolder] {
        [
            FirstRunFolder(name: "Downloads", path: "~/Downloads", fileCountText: "2,140 files", estimateText: "2 min"),
            FirstRunFolder(name: "Desktop", path: "~/Desktop", fileCountText: "480 files", estimateText: "30 s"),
            FirstRunFolder(name: "Documents", path: "~/Documents", fileCountText: "12,880 files", estimateText: "9 min")
        ]
    }

    var networkLogEntries: [NetworkLogEntry] {
        [
            NetworkLogEntry(timeText: "10:41:03", purpose: "updateCheck", host: "github.com", outcome: "deniedKillSwitch", bytesText: "—"),
            NetworkLogEntry(timeText: "09:12:55", purpose: "modelDownload", host: "huggingface.co", outcome: "allowed", bytesText: "865 MB")
        ]
    }
}

#endif
