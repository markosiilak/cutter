// The panel shown inside Final Cut Pro.
import AppKit
import AVFoundation
import UniformTypeIdentifiers

private let fcpxmlTypes = ["com.apple.finalcutpro.xml"]
    + (9...14).map { "com.apple.finalcutpro.xml.v1-\($0)" }

/// Reports when the pointer arrives over the panel.
private final class HoverView: NSView {
    var onEnter: (() -> Void)?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { onEnter?() }
}

/// Accepts clips from the Final Cut browser and files from Finder.
final class DropView: NSView {
    var onDrop: ((NSPasteboard) -> Bool)?
    let label = NSTextField(wrappingLabelWithString: "Drop a clip here\nFrom the Final Cut browser or Finder")

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(fcpxmlTypes.map { NSPasteboard.PasteboardType($0) } + [.fileURL])
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.cornerRadius = 8
        layer?.borderColor = NSColor.tertiaryLabelColor.cgColor
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            heightAnchor.constraint(equalToConstant: 100),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDrop?(sender.draggingPasteboard) ?? false
    }
}

/// Drag this back into Final Cut to import the cut project.
final class DragOutView: NSView, NSDraggingSource {
    var xml: Data? { didSet { isHidden = xml == nil } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        let label = NSTextField(labelWithString: "⠿  Drag me to a Final Cut event")
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 44),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard let xml else { return }
        let item = NSPasteboardItem()
        for type in ["com.apple.finalcutpro.xml.v1-13", "com.apple.finalcutpro.xml"] {
            item.setData(xml, forType: NSPasteboard.PasteboardType(type))
        }
        let dragging = NSDraggingItem(pasteboardWriter: item)
        let image = NSImage(systemSymbolName: "film", accessibilityDescription: nil)!
        let point = convert(event.locationInWindow, from: nil)
        dragging.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32), contents: image)
        beginDraggingSession(with: [dragging], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

private final class SliderRow: NSStackView {
    let slider: NSSlider
    private let value = NSTextField(labelWithString: "")
    private let unit: String
    var onChange: (() -> Void)?

    init(title: String, min: Double, max: Double, initial: Double, unit: String) {
        slider = NSSlider(value: initial, minValue: min, maxValue: max, target: nil, action: nil)
        self.unit = unit
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: title)
        label.widthAnchor.constraint(equalToConstant: 90).isActive = true
        value.widthAnchor.constraint(equalToConstant: 64).isActive = true
        value.alignment = .right
        slider.target = self
        slider.action = #selector(changed)
        slider.isContinuous = true
        [label, slider, value].forEach(addArrangedSubview)
        update()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func update() { value.stringValue = "\(Int(slider.doubleValue.rounded())) \(unit)" }
    @objc private func changed() {
        update()
        onChange?()
    }
}

@objc(ExtensionViewController)
final class ExtensionViewController: NSViewController {
    private let dropView = DropView(frame: .zero)
    private let dragOut = DragOutView(frame: .zero)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let threshold = SliderRow(title: "Threshold", min: -60, max: -15, initial: -35, unit: "dB")
    private let padding = SliderRow(title: "Padding", min: 0, max: 600, initial: 200, unit: "ms")
    private let minSilence = SliderRow(title: "Min. pause", min: 100, max: 2000, initial: 300, unit: "ms")
    private lazy var openButton = NSButton(title: "Open in Final Cut", target: self, action: #selector(openInFinalCut))
    private lazy var saveButton = NSButton(title: "Save FCPXML…", target: self, action: #selector(save))

    private lazy var wholeFile = NSButton(checkboxWithTitle: "Process the whole file, not just the selection",
                                          target: self, action: #selector(rebuildFromCheckbox))
    private var media: MediaInfo?
    private var clip: DroppedClip?
    private var levels: [Double] = []
    private var scopedURL: URL?
    private var task: Task<Void, Never>?
    private var copying = false
    /// The last analysed file, so that a new selection in it is instant.
    private var analysed: (url: URL, info: MediaInfo, levels: [Double])?

    override func loadView() {
        let choose = NSButton(title: "Choose File…", target: self, action: #selector(chooseFile))
        let buttons = NSStackView(views: [openButton, saveButton])
        let paste = NSButton(title: "Use Timeline Selection", target: self, action: #selector(useSelection))
        let inputs = NSStackView(views: [paste, choose])
        let stack = NSStackView(views: [dropView, inputs, wholeFile, threshold, padding, minSilence, status, dragOut, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = HoverView(frame: NSRect(x: 0, y: 0, width: 400, height: 440))
        root.onEnter = { [weak self] in self?.readSelection(explicit: false) }
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
        ])
        for row in [dropView, threshold, padding, minSilence, status, dragOut] as [NSView] {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        for row in [threshold, padding, minSilence] {
            row.onChange = { [weak self] in self?.rebuild() }
        }
        dropView.onDrop = { [weak self] in self?.receive($0) ?? false }
        setOutput(nil)
        restoreAccess()
        status.stringValue = CGPreflightPostEventAccess()
            ? "Select a clip in the timeline and move the pointer over this panel."
            : "Click “Use Timeline Selection” and allow Cutter: System Settings > Privacy & Security > Accessibility."
        view = root
    }

    private func receive(_ pasteboard: NSPasteboard) -> Bool {
        for type in fcpxmlTypes.reversed() {
            guard let data = pasteboard.data(forType: NSPasteboard.PasteboardType(type)) else { continue }
            do {
                load(try parseDroppedFCPXML(data))
                return true
            } catch {
                status.stringValue = error.localizedDescription
                return false
            }
        }
        guard let url = pasteboard.readObjects(forClasses: [NSURL.self])?.first as? URL else { return false }
        if url.pathExtension.lowercased() == "fcpxml" {
            do { load(try parseDroppedFCPXML(Data(contentsOf: url))) }
            catch { status.stringValue = error.localizedDescription }
        } else {
            load(DroppedClip(url: url))
        }
        return true
    }

    @objc private func useSelection() {
        if !CGPreflightPostEventAccess() { CGRequestPostEventAccess() }
        readSelection(explicit: true)
    }

    /// Final Cut has no API for the timeline selection, so copy it and read the
    /// clipboard. This replaces whatever was on the clipboard.
    private func readSelection(explicit: Bool) {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        let canCopy = CGPreflightPostEventAccess() && front.hasPrefix("com.apple.FinalCut")
            && NSEvent.pressedMouseButtons == 0 // not in the middle of a drag
        guard !copying, canCopy || explicit else { return }
        copying = true
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        if canCopy { postCopy() }

        Task { @MainActor in
            defer { self.copying = false }
            for _ in 0..<(canCopy ? 15 : 0) where pasteboard.changeCount == before {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            // Nothing selected: keep what is loaded. The button also accepts a
            // selection the user has already copied.
            guard explicit || pasteboard.changeCount != before else { return }
            let type = NSPasteboard.PasteboardType(timelinePasteboardType)
            guard let data = pasteboard.data(forType: type) else {
                if explicit { self.status.stringValue = "Select a clip in the timeline and move the pointer over this panel (or press ⌘C and then this button)." }
                return
            }
            do {
                let selected = try parseTimelinePasteboard(data)
                if selected.url.path == self.clip?.url.path, selected.selections == self.clip?.selections { return }
                self.load(selected)
            } catch {
                self.status.stringValue = error.localizedDescription
            }
        }
    }

    private func postCopy() {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: down) // C
            event?.flags = .maskCommand
            event?.post(tap: .cgSessionEventTap)
        }
    }

    /// Asks once for access to media outside the sandbox and remembers it.
    private func requestAccess(to url: URL) -> Bool {
        let panel = NSOpenPanel()
        panel.message = "Cutter needs permission to read the file “\(url.lastPathComponent)”. Choose the file, its folder, or the whole disk."
        panel.prompt = "Grant Access"
        panel.canChooseDirectories = true
        panel.directoryURL = url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let granted = panel.url,
              url.path == granted.path || url.path.hasPrefix(granted.path.hasSuffix("/") ? granted.path : granted.path + "/")
        else { return false }
        if let bookmark = try? granted.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]) {
            var saved = UserDefaults.standard.array(forKey: "access") as? [Data] ?? []
            saved.append(bookmark)
            UserDefaults.standard.set(saved, forKey: "access")
        }
        return true
    }

    private func restoreAccess() {
        for bookmark in UserDefaults.standard.array(forKey: "access") as? [Data] ?? [] {
            var stale = false
            let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &stale)
            _ = url?.startAccessingSecurityScopedResource()
        }
    }

    @objc private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(DroppedClip(url: url))
    }

    /// The sandbox only lets us read media through the bookmark Final Cut sends
    /// (or through a file the user picked or dropped).
    private func resolve(_ clip: DroppedClip) -> URL {
        guard let bookmark = clip.bookmark else { return clip.url }
        var stale = false
        let url = (try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale))
        return url ?? clip.url
    }

    private func load(_ clip: DroppedClip) {
        task?.cancel()
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = nil
        media = nil
        self.clip = clip
        setOutput(nil)

        let url = resolve(clip)
        if url.startAccessingSecurityScopedResource() { scopedURL = url }
        if !FileManager.default.isReadableFile(atPath: url.path), !requestAccess(to: url) {
            status.stringValue = "Without access, the file “\(url.lastPathComponent)” cannot be analyzed."
            return
        }
        dropView.label.stringValue = url.lastPathComponent
        status.stringValue = "Analyzing audio…"

        if let analysed, analysed.url == url {
            media = analysed.info
            levels = analysed.levels
            rebuild()
            return
        }
        task = Task { @MainActor in
            do {
                let info = try await loadMedia(url: url)
                let asset = AVURLAsset(url: url)
                let levels = try await windowLevels(asset: asset, windowMs: Settings().windowMs)
                try Task.checkCancellation()
                self.analysed = (url, info, levels)
                self.media = info
                self.levels = levels
                self.rebuild()
            } catch is CancellationError {
            } catch {
                self.status.stringValue = "\(error.localizedDescription)\nIf access is missing, use the “Choose File…” button."
            }
        }
    }

    @objc private func rebuildFromCheckbox() { rebuild() }

    private func clock(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }

    private func rebuild() {
        guard var media, let clip else { return }
        if let name = clip.name { media.name = name }
        let settings = Settings(thresholdDB: threshold.slider.doubleValue.rounded(),
                                paddingMs: padding.slider.doubleValue.rounded(),
                                minSilenceMs: minSilence.slider.doubleValue.rounded())
        let selections = wholeFile.state == .on ? [] : clip.selections
        let ranges = restrict(speechRanges(levels: levels, duration: media.duration, settings: settings),
                              to: selections)
        do {
            let project = try makeFCPXML(media: media, ranges: ranges,
                                         assetUID: clip.assetUID, bookmark: clip.bookmark)
            let total = selections.isEmpty ? media.duration
                : selections.reduce(0) { $0 + min($1.end, media.duration) - $1.start }
            let input = selections.isEmpty
                ? "whole file (\(clock(media.duration)))"
                : "selection only \(clock(total)), file is \(clock(media.duration))"
            var text = "Input: \(input)\nResult: \(clock(project.keptSeconds)), \(project.clipCount) cuts, "
                + "removed \(clock(max(0, total - project.keptSeconds)))"
            if clip.assetCount > 1 { text += "\nMultiple clips at once are not supported: processing only the first." }
            status.stringValue = text
            setOutput(project.xml)
        } catch {
            status.stringValue = error.localizedDescription
            setOutput(nil)
        }
    }

    private func setOutput(_ xml: Data?) {
        dragOut.xml = xml
        openButton.isEnabled = xml != nil
        saveButton.isEnabled = xml != nil
    }

    private var fileName: String { "\(media?.name ?? "cutter") (cut).fcpxml" }

    @objc private func openInFinalCut() {
        guard let xml = dragOut.xml else { return }
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
            try xml.write(to: url)
            NSWorkspace.shared.open(url)
        } catch {
            status.stringValue = error.localizedDescription
        }
    }

    @objc private func save() {
        guard let xml = dragOut.xml else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try xml.write(to: url) }
        catch { status.stringValue = error.localizedDescription }
    }
}
