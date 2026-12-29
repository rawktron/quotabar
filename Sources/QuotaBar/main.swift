import AppKit

// Kept synchronous: an `await` here would make the whole app one main-actor job, and no refresh could ever run.
let feeds = [Feed(Claude()), Feed(Codex())]
let arguments = CommandLine.arguments

if arguments.contains("--print") {
    // Fetches once and prints exactly what the menu would show.
    Task {
        for feed in feeds { await feed.refresh(ifOlderThan: 0) }
        print(feeds.map(\.title).joined(separator: "  "))
        for feed in feeds {
            print("\n" + feed.heading)
            for (label, value) in feed.lines { print("  \(label)\t\(value)") }
        }
        exit(0)
    }
    RunLoop.main.run()
} else {
    // AppKit must exist before the app creates its status item.
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    let flag = arguments.firstIndex(of: "--snapshot")
    let path = flag.flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
    let delegate = App(feeds: feeds, snapshotPath: path)
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}
