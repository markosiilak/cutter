// Menu bar helper: ⌃⌥C in Final Cut Pro removes silence from the timeline
// selection and opens the result as a new project.
import AppKit
import AVFoundation
import Carbon.HIToolbox
import ServiceManagement

private let choices: [(key: String, title: String, unit: String, values: [Double], initial: Double)] = [
    ("threshold", "Threshold", "dB", [-30, -35, -40, -45, -50, -55], -45),
    ("padding", "Padding", "ms", [0, 100, 200, 300, 500], 200),
    ("minSilence", "Min. pause", "ms", [200, 300, 500, 800, 1200], 300),
]

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var busy = false
    private var lastResult = "Select a clip in the timeline and press ⌃⌥C"
    private var hotKey: EventHotKeyRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: Dictionary(uniqueKeysWithValues: choices.map { ($0.key, $0.initial as Any) })
            .merging(["inPlace": true]) { a, _ in a })
        menu.delegate = self
        item.menu = menu
        showIdle()

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            (NSApp.delegate as? AppDelegate)?.run()
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: 0x4355_5452, id: 1) // "CUTR"
        if RegisterEventHotKey(UInt32(kVK_ANSI_C), UInt32(controlKey | optionKey), id,
                               GetApplicationEventTarget(), 0, &hotKey) != noErr {
            fail("The ⌃⌥C shortcut is already in use.")
        }
        if !CGPreflightPostEventAccess() { CGRequestPostEventAccess() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: lastResult, action: nil, keyEquivalent: "")
        if !CGPreflightPostEventAccess() {
            add("Grant Accessibility permission…", #selector(openAccessibility), to: menu)
        }
        menu.addItem(.separator())
        for choice in choices {
            let current = UserDefaults.standard.double(forKey: choice.key)
            let parent = menu.addItem(withTitle: "\(choice.title): \(Int(current)) \(choice.unit)", action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for value in choice.values {
                let option = add("\(Int(value)) \(choice.unit)", #selector(chooseValue), to: submenu)
                option.representedObject = (choice.key, value)
                option.state = value == current ? .on : .off
            }
            parent.submenu = submenu
        }
        add("Overwrite timeline", #selector(toggleInPlace), to: menu).state =
            UserDefaults.standard.bool(forKey: "inPlace") ? .on : .off
        menu.addItem(.separator())
        add("Launch at login", #selector(toggleLogin), to: menu).state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(withTitle: "Quit Cutter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func chooseValue(_ sender: NSMenuItem) {
        guard let (key, value) = sender.representedObject as? (String, Double) else { return }
        UserDefaults.standard.set(value, forKey: key)
    }

    @objc private func toggleInPlace() {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "inPlace"), forKey: "inPlace")
    }

    @objc private func openAccessibility() {
        CGRequestPostEventAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { fail(error.localizedDescription) }
    }

    private func showIdle() { item.button?.title = "✂︎" }

    private func fail(_ message: String) {
        lastResult = message
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Cutter"
        alert.informativeText = message
        alert.runModal()
    }

    func run() {
        guard !busy else { return }
        guard let fcp = NSWorkspace.shared.frontmostApplication,
              fcp.bundleIdentifier?.hasPrefix("com.apple.FinalCut") == true,
              let fcpURL = fcp.bundleURL
        else { NSSound.beep(); return }
        guard CGPreflightPostEventAccess() else {
            fail("Allow Cutter Hotkey: System Settings > Privacy & Security > Accessibility.")
            return
        }
        busy = true
        item.button?.title = "✂︎ …"

        Task { @MainActor in
            defer {
                self.busy = false
                self.showIdle()
            }
            do {
                let clip = try await self.copySelection()
                if UserDefaults.standard.bool(forKey: "inPlace") {
                    try await self.cutInPlace(clip, in: fcp)
                    return
                }
                let project = try await self.cut(clip)
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(clip.url.deletingPathExtension().lastPathComponent) (cut).fcpxml")
                try project.xml.write(to: url)
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: fcpURL, configuration: .init())
                self.lastResult = String(format: "Last: %d cuts, %d:%02d", project.clipCount,
                                         Int(project.keptSeconds) / 60, Int(project.keptSeconds) % 60)
                if clip.assetCount > 1 {
                    self.fail("The selection contains multiple different files. Only the clips from the first file were cut.")
                }
            } catch {
                self.fail(error.localizedDescription)
            }
        }
    }

    /// Sends ⌘C to Final Cut and reads what it put on the clipboard.
    @MainActor private func copySelection() async throws -> DroppedClip {
        // Wait for ⌃⌥ to be released, or Final Cut would see ⌃⌥⌘C.
        let held: CGEventFlags = [.maskControl, .maskAlternate]
        for _ in 0..<60 where !CGEventSource.flagsState(.combinedSessionState).intersection(held).isEmpty {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cgSessionEventTap)
        }
        for _ in 0..<30 where pasteboard.changeCount == before {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard pasteboard.changeCount != before,
              let data = pasteboard.data(forType: .init(timelinePasteboardType))
        else { throw CutterError("Select a clip or range in the timeline first.") }
        return try parseTimelinePasteboard(data)
    }

    private func analyse(_ clip: DroppedClip) async throws -> (MediaInfo, [TimeSpan]) {
        let defaults = UserDefaults.standard
        let settings = Settings(thresholdDB: defaults.double(forKey: "threshold"),
                                paddingMs: defaults.double(forKey: "padding"),
                                minSilenceMs: defaults.double(forKey: "minSilence"))
        var media = try await loadMedia(url: clip.url)
        if let name = clip.name { media.name = name }
        let levels = try await windowLevels(asset: AVURLAsset(url: clip.url), windowMs: settings.windowMs)
        return (media, speechRanges(levels: levels, duration: media.duration, settings: settings))
    }

    private func cut(_ clip: DroppedClip) async throws -> CutProject {
        let (media, speech) = try await analyse(clip)
        return try makeFCPXML(media: media, ranges: restrict(speech, to: clip.selections),
                              assetUID: clip.assetUID, bookmark: clip.bookmark)
    }

    @MainActor private func cutInPlace(_ clip: DroppedClip, in fcp: NSRunningApplication) async throws {
        if clip.assetCount > 1 {
            throw CutterError("To overwrite, select clips from a single file.")
        }
        let (media, speech) = try await analyse(clip)
        if restrict(speech, to: clip.selections).isEmpty {
            throw CutterError("No speech found in the selection. Try a lower threshold.")
        }
        let editor = Editor(app: fcp)
        let timecode = Timecode(fps: Int(media.rate.fps.rounded()), drop: false)

        // Where the selection sits on the timeline. Its length must match the
        // copied clips, otherwise there are gaps or retimed clips in between.
        try await editor.press(kVK_ANSI_I, .maskShift)
        try await editor.pause(200)
        let first = try await editor.playhead()
        try await editor.press(kVK_ANSI_O, .maskShift)
        try await editor.pause(200)
        let last = try await editor.playhead()
        let counter = Timecode(fps: timecode.fps, drop: first.contains(";"))
        let length = clip.selections.reduce(0) { $0 + Int((($1.end - $1.start) * media.rate.fps).rounded()) }
        guard let start = counter.frames(first), let end = counter.frames(last),
              end - start == length || end - start == length - 1
        else {
            throw CutterError("The selection must be one clip or consecutive clips without gaps. Nothing was changed.")
        }
        let silent = silentFrames(speech: speech, selections: clip.selections,
                                  fps: media.rate.fps, timelineStart: start)
        if silent.isEmpty { throw CutterError("No silence found. Nothing was changed.") }

        let seconds = silent.reduce(0) { $0 + $1.count } / timecode.fps
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Removing \(silent.count) silent cuts (\(seconds / 60) min \(seconds % 60) s)"
        alert.informativeText = "The project will be modified. A snapshot is made first. "
            + "Do not touch the keyboard or mouse. Hold Esc to cancel."
        alert.addButton(withTitle: "Cut")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        fcp.activate()
        try await editor.pause(800)

        try editor.menu(["Edit", "Snapshot Project"])
        try await editor.pause(1500)
        try await editor.delete(silent, counter, inclusive: end - start == length - 1) {
            self.item.button?.title = "✂︎ \($0)"
        }
        lastResult = "Last: removed \(silent.count) cuts, \(seconds / 60) min \(seconds % 60) s"
        NSSound(named: "Glass")?.play()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
