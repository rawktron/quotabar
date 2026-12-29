import AppKit

/// Saves a picture of this app's own on-screen windows (menu bar item and open menu), then quits.
/// Capturing its own windows needs no Screen Recording permission.
@MainActor
func snapshotOwnWindows(to path: String) {
    let all = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[CFString: Any]] ?? []
    let mine = all.filter { $0[kCGWindowOwnerPID] as? Int32 == getpid() }
    var ids = mine.compactMap { ($0[kCGWindowNumber] as? Int).flatMap { UnsafeRawPointer(bitPattern: $0) } }
    guard let list = CFArrayCreate(nil, ids.withUnsafeMutableBufferPointer {
        UnsafeMutableRawPointer($0.baseAddress!).assumingMemoryBound(to: UnsafeRawPointer?.self)
    }, ids.count, nil), let image = CGImage(windowListFromArrayScreenBounds: .null, windowArray: list, imageOption: []),
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
        (try? png.write(to: URL(fileURLWithPath: path))) != nil
    else {
        print("Snapshot failed (\(mine.count) windows)")
        exit(1)
    }
    print("Saved \(mine.count) windows to \(path)")
    exit(0)
}
