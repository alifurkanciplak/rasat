import AppKit
import RasatCore
import SwiftUI

/// Menu bar readout and its popover. Text is only redrawn when it changes.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    static let shared = StatusItemController()
    var openWindowAction: (() -> Void)?
    private var item: NSStatusItem?
    private let popover = NSPopover()
    private var lastText = ""
    private var latest: [Metric: Double] = [:]

    func update() {
        let preferences = Preferences.shared
        if preferences.showsMenuBar, item == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.image = NSImage(systemSymbolName: "scope", accessibilityDescription: "Rasat")
            item.button?.imagePosition = .imageLeading
            item.button?.target = self
            item.button?.action = #selector(toggle)
            self.item = item
            popover.behavior = .transient
            popover.delegate = self
            Observatory.shared.onFrame = { [weak self] in self?.show($0) }
        } else if !preferences.showsMenuBar, let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
        lastText = ""
        redraw()
    }

    private func show(_ frame: Frame) {
        latest.merge(frame.values) { $1 }
        redraw()
    }

    private func redraw() {
        guard let button = item?.button else { return }
        let items = Preferences.shared.menuItems
        let parts: [String] = Preferences.MenuItem.allCases.filter(items.contains).compactMap { item in
            switch item {
            case .temperature: latest[.tempCPU].map { Format.celsius($0) }
            case .cpu: latest[.cpu].map { "CPU " + Format.percent($0) }
            case .gpu: latest[.gpu].map { "GPU " + Format.percent($0) }
            case .memory: latest[.memoryPressure].map { "BEL " + Format.percent($0) }
            case .power: latest[.powerSystem].map { Format.number($0, digits: 1) + " W" }
            case .network: latest[.netIn].map { "↓" + Format.rate($0) }
            }
        }
        let text = parts.joined(separator: "  ")
        guard text != lastText else { return }
        lastText = text
        button.attributedTitle = NSAttributedString(string: text.isEmpty ? "" : " " + text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)])
        button.setAccessibilityLabel("Rasat, \(text)")
    }

    @objc private func toggle() {
        guard let button = item?.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        Observatory.shared.setVisible(popover: true)
        popover.contentViewController = NSHostingController(rootView: MenuPanel().environment(Observatory.shared))
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        Observatory.shared.setVisible(popover: false)
        popover.contentViewController = nil // releases the view tree while hidden
    }

    func openMainWindow(page: Page? = nil) {
        popover.performClose(nil)
        if let page { Observatory.shared.page = page }
        NSApp.setActivationPolicy(.regular)
        openWindowAction?()
        NSApp.activate()
    }
}

struct MenuPanel: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        let h = model.headline
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(h.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(h.severity.map(Ink.severity) ?? Ink.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let b = model.battery {
                    Text(summary(b)).font(.label).foregroundStyle(Ink.muted)
                }
            }
            VStack(spacing: 0) {
                row(.processor, "CPU", Format.percent(model.cpu.total), .cpu)
                row(.processor, "GPU", model.gpu.map { Format.percent($0.utilization) } ?? "–", .gpu)
                row(.heat, "CPU sıcaklığı", model.thermal.cpu.map { Format.celsius($0) } ?? "–", .tempCPU)
                row(.memory, "Bellek baskısı", model.memory.pressurePercent.map { Format.percent($0) } ?? "–", .memoryPressure)
                row(.energy, "Sistem gücü", model.power.system.map(Format.watts) ?? "–", .powerSystem)
                row(.network, "İndirme", Format.rate(model.network.inRate), .netIn)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("En yoğun süreçler").font(.labelStrong).foregroundStyle(Ink.muted)
                let top = model.processes.filter { ($0.cpu ?? 0) > 0 }.sorted { $0.cpu! > $1.cpu! }.prefix(4)
                if top.isEmpty { Text("Ölçülüyor").font(.label).foregroundStyle(Ink.muted).padding(.vertical, 4) }
                ForEach(top) { RankRow(name: $0.name, icon: IconCache.shared.icon(for: $0), value: Format.percent($0.cpu!, digits: 1)) }
            }
            HStack {
                Button("Rasat'ı aç") { StatusItemController.shared.openMainWindow() }.keyboardShortcut(.defaultAction)
                Spacer()
                Button("Çık") { NSApp.terminate(nil) }
            }
        }
        .padding(16)
        .frame(width: 300)
        .background(Ink.canvas)
    }

    private func summary(_ b: BatteryReading) -> String {
        let level = Format.percent(b.level)
        if b.isExternal { return "Adaptör bağlı, \(level)" }
        guard let minutes = b.minutesToEmpty else { return "Pilde, \(level)" }
        return "Pilde, \(level), yaklaşık \(Format.duration(Double(minutes) * 60)) kaldı"
    }

    private func row(_ page: Page, _ label: String, _ value: String, _ metric: Metric) -> some View {
        Button { StatusItemController.shared.openMainWindow(page: page) } label: {
            HStack(spacing: 10) {
                Text(label).font(.label).foregroundStyle(Ink.muted).frame(width: 92, alignment: .leading)
                Sparkline(points: model.live[metric] ?? [], domain: model.liveDomain, color: metric.color, fixed: metric.unit == .percent ? 100 : nil)
                    .frame(height: 18)
                Text(value).font(.reading(14)).foregroundStyle(Ink.text).frame(width: 74, alignment: .trailing).lineLimit(1)
            }
            .padding(.vertical, 5).contentShape(Rectangle())
        }
        .buttonStyle(RowStyle())
        .accessibilityElement(children: .combine)
    }
}

struct Sparkline: View {
    var points: [HistoryPoint]
    var domain: ClosedRange<Double>
    var color: Color
    var fixed: Double?

    var body: some View {
        Canvas { context, size in
            let high = fixed ?? max(points.map(\.maximum).max() ?? 1, 0.001) * 1.1
            var line = Path()
            for (i, p) in points.enumerated() {
                let x = CGFloat((p.time - domain.lowerBound) / (domain.upperBound - domain.lowerBound)) * size.width
                let y = size.height - 1 - CGFloat(min(1, p.average / high)) * (size.height - 2)
                // Time without records stays blank.
                let isGap = i > 0 && p.time - points[i - 1].time > 35
                if i == 0 || isGap { line.move(to: CGPoint(x: x, y: y)) } else { line.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(line, with: .color(color), lineWidth: 1.3)
        }
        .accessibilityHidden(true)
    }
}
