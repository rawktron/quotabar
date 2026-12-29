import AppKit

/// The last known state of one provider, and when it may next be asked.
@MainActor
final class Feed {
    let provider: any Provider
    private(set) var usage: Usage?
    private(set) var updated: Date?
    private(set) var error: String?
    private var lastAttempt = Date.distantPast
    private var blockedUntil = Date.distantPast
    private var running = false

    init(_ provider: any Provider) { self.provider = provider }

    func refresh(ifOlderThan age: TimeInterval, userAsked: Bool = false) async {
        let now = Date()
        guard !running, now >= blockedUntil, now.timeIntervalSince(lastAttempt) >= age else { return }
        running = true
        defer { running = false }
        lastAttempt = now
        do {
            usage = try await provider.fetch(userAsked: userAsked)
            updated = Date()
            error = nil
        } catch let failure as FetchError {
            error = failure.message
            if let wait = failure.retryAfter { blockedUntil = Date().addingTimeInterval(wait) }
        } catch is URLError {
            error = "Can't connect."
        } catch {
            self.error = "Unexpected response."
        }
    }

    /// Short menu bar text. Numbers over 30 minutes old become "?".
    var title: String {
        guard let left = usage?.leastLeft, let updated, Date().timeIntervalSince(updated) < 1800 else {
            return "\(provider.initial) ?"
        }
        return "\(provider.initial) \(percent(left))"
    }

    var heading: String {
        guard let plan = usage?.plan, !plan.isEmpty else { return provider.name }
        return "\(provider.name) · \(plan.capitalized)"
    }

    var lines: [Row] {
        var lines = usage.map { rows(for: $0) } ?? []
        if let error { lines.append(Row(label: "", value: error)) }
        if lines.isEmpty { lines.append(Row(label: "", value: "Loading…")) }
        return lines
    }
}

@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let interval: TimeInterval = 300

    private let feeds: [Feed]
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var timer: Timer?

    private let snapshotPath: String?

    /// With a `snapshotPath`, opens the real menu, saves a picture of it and quits.
    init(feeds: [Feed], snapshotPath: String?) {
        self.feeds = feeds
        self.snapshotPath = snapshotPath
    }

    func applicationDidFinishLaunching(_: Notification) {
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(pause), name: NSWorkspace.screensDidSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(resume), name: NSWorkspace.screensDidWakeNotification, object: nil)
        updateTitle()
        resume()
        if let snapshotPath {
            // The click blocks while the menu is open, so the picture is scheduled first.
            for (delay, action) in [(4.0, #selector(snapshot)), (2.0, #selector(openMenu))] {
                RunLoop.main.add(
                    Timer(timeInterval: delay, target: self, selector: action, userInfo: snapshotPath, repeats: false),
                    forMode: .common)
            }
        }
    }

    @objc private func openMenu() { statusItem.button?.performClick(nil) }

    @objc private func snapshot(_ timer: Timer) {
        if let path = timer.userInfo as? String { snapshotOwnWindows(to: path) }
    }

    @objc private func pause() {
        timer?.invalidate()
        timer = nil
    }

    @objc private func resume() {
        pause()
        let timer = Timer(timeInterval: Self.interval, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        // Lets macOS run this alongside other work instead of waking the CPU for it.
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh(ifOlderThan: 60)
    }

    @objc private func tick() { refresh(ifOlderThan: 60) }

    @objc private func refreshNow() { refresh(ifOlderThan: 0, userAsked: true) }

    private func refresh(ifOlderThan age: TimeInterval, userAsked: Bool = false) {
        for feed in feeds {
            Task {
                await feed.refresh(ifOlderThan: age, userAsked: userAsked)
                updateTitle()
                if menuIsOpen { rebuildMenu() }
            }
        }
    }

    private func updateTitle() {
        let title = feeds.map(\.title).joined(separator: "  ")
        if statusItem.button?.title != title { statusItem.button?.title = title }
    }

    // MARK: Menu, built only while open

    private var menuIsOpen = false

    func menuNeedsUpdate(_: NSMenu) { rebuildMenu() }

    func menuWillOpen(_: NSMenu) {
        menuIsOpen = true
        refresh(ifOlderThan: 60)
    }

    func menuDidClose(_: NSMenu) { menuIsOpen = false }

    private func rebuildMenu() {
        menu.removeAllItems()
        for feed in feeds {
            let item = NSMenuItem()
            item.view = Self.section(feed)
            menu.addItem(item)
            menu.addItem(.separator())
        }
        let updated = feeds.compactMap(\.updated).min()
        let age = updated.map { Int(Date().timeIntervalSince($0) / 60) }
        let suffix = age.map { $0 < 1 ? " (updated just now)" : " (updated \($0) min ago)" } ?? ""
        let refresh = NSMenuItem(title: "Refresh" + suffix, action: #selector(refreshNow), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
    }

    /// A static picture, drawn only when the menu is.
    private static func bar(_ left: Double) -> NSAttributedString {
        let image = NSImage(size: NSSize(width: 78, height: 6), flipped: false) { rect in
            var track = rect
            track.size.width -= 8  // gap before the text
            NSColor.tertiaryLabelColor.setFill()
            NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3).fill()
            NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3).addClip()
            NSColor.controlAccentColor.setFill()
            NSRect(x: 0, y: 0, width: track.width * left / 100, height: track.height).fill()
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(x: 0, y: 2, width: image.size.width, height: image.size.height)
        return NSAttributedString(attachment: attachment)
    }

    private static func section(_ feed: Feed) -> NSView {
        let size = NSFont.systemFontSize
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .left, location: 90)]
        style.headIndent = 90
        style.lineSpacing = 3
        let text = NSMutableAttributedString(string: feed.heading, attributes: [
            .font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
        ])
        for line in feed.lines {
            text.append(NSAttributedString(string: "\n\(line.label)\t", attributes: [
                .font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: style,
            ]))
            if let left = line.bar { text.append(bar(left)) }
            text.append(NSAttributedString(string: line.value, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular),
                .foregroundColor: line.label.isEmpty ? NSColor.secondaryLabelColor : NSColor.labelColor,
                .paragraphStyle: style,
            ]))
        }
        let field = NSTextField(labelWithAttributedString: text)
        field.maximumNumberOfLines = 0
        field.setFrameSize(field.fittingSize)
        field.setFrameOrigin(NSPoint(x: 14, y: 5))
        let view = NSView(frame: NSRect(x: 0, y: 0, width: field.frame.width + 28, height: field.frame.height + 10))
        view.addSubview(field)
        return view
    }
}
