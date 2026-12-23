import AppKit
import RasatCore
import SwiftUI

struct RasatApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = Observatory.shared
    @Environment(\.openWindow) private var openWindow

    /// Starts without the window, for people who only want the menu bar readout.
    static let startsInMenuBar = CommandLine.arguments.contains("--menubar")

    var body: some Scene {
        // Registered here and not in the window, because the window may never have been open.
        let _ = StatusItemController.shared.openWindowAction = { openWindow(id: "main") }
        Window("Rasat", id: "main") {
            RootView().environment(model).tint(Ink.cpu)
        }
        .defaultSize(width: 1240, height: 860)
        // Without this, quitting from the menu bar with the window closed makes the next launch show nothing at all.
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(Self.startsInMenuBar ? .suppressed : .presented)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Git") {
                ForEach(Array(Page.allCases.enumerated()), id: \.element) { i, page in
                    if i < 9 {
                        Button(page.title) { model.page = page }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                    } else {
                        Button(page.title) { model.page = page }
                    }
                }
            }
            CommandGroup(after: .toolbar) {
                Button(model.isPaused ? "Ölçümü sürdür" : "Ölçümü duraklat") { model.isPaused.toggle() }.keyboardShortcut("p", modifiers: [.command, .shift])
                Toggle("Üstte tut", isOn: Binding(get: { Preferences.shared.staysOnTop }, set: { Preferences.shared.staysOnTop = $0; WindowWatcher.applyLevel() }))
                    .keyboardShortcut("t", modifiers: [.command, .shift])
            }
        }
        Settings { SettingsView().environment(model) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.appearance = Preferences.shared.appearance.nsAppearance
        StatusItemController.shared.update()
        Task { await Observatory.shared.launch() }
        // "-page heat" on the command line opens that page. AppKit would take a "--page heat" value for a file to open.
        if let page = UserDefaults.standard.string(forKey: "page").flatMap(Page.init) { Observatory.shared.page = page }
        // Launch Services asks for the window. An executable started from a shell never gets that request.
        if !RasatApp.startsInMenuBar {
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                if !NSApp.windows.contains(where: { $0.canBecomeMain }) { StatusItemController.shared.openMainWindow() }
            }
        }
        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 1 {
            Snapshotter.run(into: CommandLine.arguments[i + 1])
        }
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !Preferences.shared.showsMenuBar }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { StatusItemController.shared.openMainWindow() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ProcessTraffic.stopAll()
        Task {
            await Observatory.shared.sampler.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct RootView: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: Binding(get: { model.page }, set: { if let p = $0 { model.page = p } })) {
                SwiftUI.Section { SidebarRow(page: .overview) }
                SwiftUI.Section("Kaynaklar") { ForEach([Page.processor, .heat, .memory, .storage, .network, .energy]) { SidebarRow(page: $0) } }
                SwiftUI.Section("Analiz") { ForEach([Page.processes, .timeline, .insights, .inventory]) { SidebarRow(page: $0) } }
            }
            .navigationSplitViewColumnWidth(min: 196, ideal: 214, max: 260)
        } detail: {
            Group {
                if model.hasData { detail } else { ProgressView("İlk ölçüm alınıyor").controlSize(.small) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Ink.canvas)
            .toolbarBackground(Ink.canvas, for: .windowToolbar)
            .toolbar {
                ToolbarItem {
                    Button { model.isPaused.toggle() } label: {
                        Label(model.isPaused ? "Sürdür" : "Duraklat", systemImage: model.isPaused ? "play.fill" : "pause.fill")
                    }
                    .help(model.isPaused ? "Ölçümü sürdür" : "Ölçümü duraklat")
                }
            }
        }
        .navigationTitle(model.isPaused ? "Rasat (duraklatıldı)" : "Rasat")
        .frame(minWidth: 860, minHeight: 560)
        .background(WindowWatcher())
    }

    @ViewBuilder private var detail: some View {
        switch model.page {
        case .overview: OverviewPage()
        case .processor: ProcessorPage()
        case .heat: HeatPage()
        case .memory: MemoryPage()
        case .storage: StoragePage()
        case .network: NetworkPage()
        case .energy: EnergyPage()
        case .processes: ProcessesPage()
        case .timeline: TimelinePage()
        case .insights: InsightsPage()
        case .inventory: InventoryPage()
        }
    }
}

/// Navigation entry that doubles as a live readout.
private struct SidebarRow: View {
    @Environment(Observatory.self) private var model
    var page: Page

    var body: some View {
        HStack {
            Label(page.title, systemImage: page.symbol)
            Spacer(minLength: 4)
            if let value { Text(value).font(.reading(12)).foregroundStyle(.secondary).lineLimit(1) }
        }
        .tag(page)
        .accessibilityElement(children: .combine)
    }

    private var value: String? {
        guard model.hasData else { return nil }
        switch page {
        case .processor: return Format.percent(model.cpu.total)
        case .heat: return model.thermal.cpu.map { Format.celsius($0) }
        case .memory: return Format.bytes(model.memory.used)
        case .storage: return model.systemVolume.map { Format.storage($0.available) }
        case .network: return Format.rate(model.network.inRate + model.network.outRate)
        case .energy: return model.power.system.map(Format.watts) ?? model.battery.map { Format.percent($0.level) }
        case .processes: return model.processes.isEmpty ? nil : "\(model.processes.count)"
        case .insights: return model.report.flatMap { $0.findings.isEmpty ? nil : "\($0.findings.count)" }
        default: return nil
        }
    }
}

/// Reports whether the main window can actually be seen, so sampling and drawing slow down when it cannot.
private struct WindowWatcher: NSViewRepresentable {
    @MainActor static func applyLevel() {
        let isOnTop = Preferences.shared.staysOnTop || CommandLine.arguments.contains("--on-top")
        NSApp.windows.first { $0.canBecomeMain }?.level = isOnTop ? .floating : .normal
    }

    func makeNSView(context: Context) -> WatcherView { WatcherView() }
    func updateNSView(_ view: WatcherView, context: Context) {}

    final class WatcherView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { Observatory.shared.setVisible(window: false); return }
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(changed), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            center.addObserver(self, selector: #selector(closing), name: NSWindow.willCloseNotification, object: window)
            changed()
            DispatchQueue.main.async { WindowWatcher.applyLevel() }
        }

        @objc private func changed() {
            var isVisible = window?.occlusionState.contains(.visible) ?? false
            #if DEBUG
            if CommandLine.arguments.contains("--snapshot") { isVisible = true }
            #endif
            Observatory.shared.setVisible(window: isVisible)
            if isVisible, NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        }

        @objc private func closing() {
            Observatory.shared.setVisible(window: false)
            let preferences = Preferences.shared
            if preferences.showsMenuBar, preferences.hidesDockIcon { NSApp.setActivationPolicy(.accessory) }
        }
    }
}
