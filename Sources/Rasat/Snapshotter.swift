#if DEBUG
import AppKit
import RasatCore
import SwiftUI

/// Debug builds only: walks through every page in both appearances and saves this app's own window as PNG.
@MainActor
enum Snapshotter {
    private typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// Below ordinary windows, so a run never covers the user's work. Capturing does not need the window to be exposed.
    private static let backLevel = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)

    static func run(into folder: String) {
        let arguments = ProcessInfo.processInfo.environment
        let pages = arguments["RASAT_PAGES"].map { $0.split(separator: ",").compactMap { Page(rawValue: String($0)) } } ?? Page.allCases
        let looks = (arguments["RASAT_LOOKS"] ?? "light,dark").split(separator: ",").map(String.init)
        let size = (arguments["RASAT_SIZE"] ?? "1240x860").split(separator: "x").compactMap { Double($0) }
        let warmup = Double(arguments["RASAT_WARMUP"] ?? "8") ?? 8
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        Task {
            try? await Task.sleep(for: .seconds(1))
            guard let window = NSApp.windows.first(where: { $0.canBecomeMain }) else { exit(1) }
            // A shifted origin keeps parallel runs from fully covering each other.
            let shift = Double(arguments["RASAT_SHIFT"] ?? "0") ?? 0
            window.setFrame(NSRect(x: 20 + shift, y: 20 + shift, width: size[0], height: size[1]), display: true)
            window.isRestorable = false
            window.deminiaturize(nil)
            window.level = backLevel
            window.orderFrontRegardless()
            try? await Task.sleep(for: .seconds(warmup))
            if let path = arguments["RASAT_SCAN"] {
                Observatory.shared.scan.start(path, name: (path as NSString).lastPathComponent)
                try? await Task.sleep(for: .seconds(4))
            }
            for look in looks {
                NSApp.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
                for page in pages {
                    Observatory.shared.page = page
                    try? await Task.sleep(for: .seconds(page == .network ? 5 : 2.6))
                    save(window, "\(folder)/\(page.rawValue)-\(look).png")
                    if arguments["RASAT_FULL"] != nil { saveFullPage(page, look, folder, width: size[0] - 214) }
                }
                let panel = NSWindow(contentRect: .init(x: 80, y: 200, width: 300, height: 480), styleMask: [.borderless], backing: .buffered, defer: false)
                panel.isReleasedWhenClosed = false
                panel.contentView = NSHostingView(rootView: MenuPanel().environment(Observatory.shared))
                panel.level = backLevel
                panel.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(1))
                save(panel, "\(folder)/menu-\(look).png")
                panel.orderOut(nil)
                let settings = NSWindow(contentRect: .init(x: 80, y: 120, width: 560, height: 560), styleMask: [.titled], backing: .buffered, defer: false)
                settings.isReleasedWhenClosed = false
                settings.contentView = NSHostingView(rootView: SettingsView().environment(Observatory.shared).tint(Ink.cpu))
                settings.level = backLevel
                settings.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(1))
                save(settings, "\(folder)/settings-\(look).png")
                settings.orderOut(nil)
            }
            // terminate(_:) waits in a nested run loop, which would block this main actor task forever.
            fflush(stdout)
            exit(0)
        }
    }

    /// Scrolls the page's scroll view to its end and captures once more.
    private static func saveFullPage(_ page: Page, _ look: String, _ folder: String, width: Double) {
        guard let window = NSApp.windows.first(where: { $0.canBecomeMain }), let root = window.contentView else { return }
        func scrollViews(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrollViews) }
        guard let scroll = scrollViews(root).max(by: { $0.frame.width < $1.frame.width }), let document = scroll.documentView else { return }
        let end = document.frame.height - scroll.contentView.bounds.height
        guard end > 20 else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? end : 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        save(window, "\(folder)/\(page.rawValue)-\(look)-end.png")
    }

    private static func save(_ window: NSWindow, _ path: String) {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        let capture = unsafeBitCast(symbol, to: Capture.self)
        guard let image = capture(.null, 8, UInt32(max(0, window.windowNumber)), 1)?.takeRetainedValue() else {
            print("No image for \(path): window \(window.windowNumber), visible \(window.isVisible), miniaturized \(window.isMiniaturized), on active space \(window.isOnActiveSpace)")
            return
        }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
