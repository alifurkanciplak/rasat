import RasatCore
import SwiftUI

struct OverviewPage: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Headline()
                Split(trailingWidth: 272, threshold: 780) {
                    VStack(alignment: .leading, spacing: 6) {
                        LandscapeView().frame(height: 360)
                        LandscapeKey()
                    }
                } trailing: {
                    ReadingsColumn()
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Son dakikalar").font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.text)
                        Spacer()
                        Button("Zaman çizelgesini aç") { model.page = .timeline }.buttonStyle(.link)
                    }
                    LiveStrip()
                }
            }
            .padding(.horizontal, 28).padding(.top, 12).padding(.bottom, 32)
            .frame(maxWidth: 1360, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Ink.canvas)
    }
}

private struct Headline: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        let h = model.headline
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(h.title)
                    .font(.system(size: 30, weight: .semibold)).foregroundStyle(h.severity.map(Ink.severity) ?? Ink.text)
                    .contentTransition(.opacity).animation(.easeOut(duration: 0.25), value: h.title)
                Text(h.detail).font(.system(size: 14)).foregroundStyle(Ink.muted)
            }
            Spacer()
            if let count = model.report?.findings.count, count > 0 {
                Button("\(count) gözlem") { model.page = .insights }
                    .controlSize(.large)
                    .help("Etkin gözlemleri ve dayandıkları ölçümleri göster")
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct LandscapeView: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        let (blocks, groups) = build()
        Topography(blocks: blocks, groups: groups) { model.page = $0 }
            .help("Döndürmek için sürükle. Ayrıntı için bir etikete tıkla.")
    }

    private func build() -> ([Topography.Block], [Topography.Group]) {
        let neutral = SIMD3<Double>(0.45, 0.55, 0.53), green = SIMD3<Double>(0.24, 0.60, 0.48)
        var blocks: [Topography.Block] = []
        var groups: [Topography.Group] = []

        let thermal = model.thermal
        let e = model.cpu.cores.filter { $0.kind == .efficiency }, p = model.cpu.cores.filter { $0.kind == .performance }
        func cluster(_ cores: [CoreReading], area: CGRect, columns: Int, celsius: Double?) {
            let rows = max(1, Int((Double(cores.count) / Double(columns)).rounded(.up)))
            let w = area.width / CGFloat(columns), h = area.height / CGFloat(rows)
            for (i, core) in cores.enumerated() {
                let frame = CGRect(x: area.minX + CGFloat(i % columns) * w, y: area.minY + CGFloat(i / columns) * h, width: w, height: h).insetBy(dx: 1, dy: 1)
                blocks.append(.init(group: groups.count, frame: frame, level: core.usage / 100, celsius: celsius, tint: neutral, label: core.name))
            }
        }
        func summary(_ use: Double?, _ mhz: Double?, _ celsius: Double?) -> String {
            [use.map { Format.percent($0) }, mhz.map(Format.frequency), celsius.map { Format.celsius($0) }].compactMap { $0 }.joined(separator: "  ")
        }
        if !e.isEmpty {
            cluster(e, area: CGRect(x: 4, y: 36, width: 30, height: 22), columns: 3, celsius: thermal.average(.cpuE))
            groups.append(.init(title: "E kümesi", detail: summary(model.cpu.efficiency, model.cpu.freqE, thermal.average(.cpuE)), page: .processor))
        }
        if !p.isEmpty {
            cluster(p, area: CGRect(x: 4, y: 4, width: 30, height: 24), columns: max(2, p.count / 2), celsius: thermal.average(.cpuP))
            groups.append(.init(title: "P kümesi", detail: summary(model.cpu.performance, model.cpu.freqP, thermal.average(.cpuP)), page: .processor))
        }
        if let gpu = model.gpu {
            blocks.append(.init(group: groups.count, frame: CGRect(x: 39, y: 5, width: 28, height: 52), level: gpu.utilization / 100,
                                celsius: thermal.average(.gpu), tint: neutral, tiles: (2, 4)))
            groups.append(.init(title: "GPU", detail: summary(gpu.utilization, gpu.megahertz, thermal.average(.gpu)), page: .processor))
        }
        if model.memory.physical > 0 {
            blocks.append(.init(group: groups.count, frame: CGRect(x: 78.5, y: 4, width: 9, height: 54), level: model.memory.used / model.memory.physical,
                                celsius: nil, tint: green, tiles: (1, 2), hasShell: true))
            groups.append(.init(title: "Birleşik bellek", detail: Format.bytes(model.memory.used), page: .memory))
        }
        if let disk = model.systemVolume {
            blocks.append(.init(group: groups.count, frame: CGRect(x: 96, y: 3, width: 14, height: 19), level: disk.used / disk.capacity,
                                celsius: thermal.ssd, tint: neutral, hasShell: true))
            groups.append(.init(title: "SSD", detail: summary(disk.used / disk.capacity * 100, nil, thermal.ssd), page: .storage))
        }
        if let battery = model.battery {
            blocks.append(.init(group: groups.count, frame: CGRect(x: 96, y: 33, width: 14, height: 26), level: battery.level / 100,
                                celsius: battery.temperature, tint: neutral, hasShell: true))
            groups.append(.init(title: "Pil", detail: summary(battery.level, nil, battery.temperature), page: .energy))
        }
        return (blocks, groups)
    }
}

private struct LandscapeKey: View {
    var body: some View {
        HStack(spacing: 18) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.and.down").imageScale(.small)
                Text("Yükseklik: kullanım veya doluluk")
            }
            HStack(spacing: 6) {
                Text("25°")
                LinearGradient(colors: stride(from: 25.0, through: 92, by: 6).map { Ink.heat($0) }, startPoint: .leading, endPoint: .trailing)
                    .frame(width: 92, height: 7).clipShape(RoundedRectangle(cornerRadius: 2))
                Text("90° küme ortalaması")
            }
            Text("Şematik yerleşim").help("Blokların yeri gerçek kalıp planını göstermez. GPU çekirdekleri için macOS yalnızca toplam kullanım bildirir.")
        }
        .font(.small).foregroundStyle(Ink.muted)
        .accessibilityElement(children: .combine)
    }
}

private struct ReadingsColumn: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row("Bellek", .memory) { Reading(bytes: model.memory.used, size: 22) }
            row("Bellek baskısı", .memory) {
                Text(model.memory.pressure.title).font(.reading(18)).foregroundStyle(pressureColor)
            }
            row("Takas", .memory) { Reading(bytes: model.memory.swapUsed, size: 18) }
            row("Diskte kullanılabilir", .storage) {
                if let v = model.systemVolume { Reading(bytes: v.available, base: 1000, size: 18) } else { missing }
            }
            row("Disk etkinliği", .storage) { Reading(bytes: model.disk.read + model.disk.write, base: 1000, suffix: "/sn", size: 18) }
            row("Ağ", .network) {
                HStack(spacing: 10) {
                    Text("↓ " + Format.rate(model.network.inRate)).foregroundStyle(Ink.text)
                    Text("↑ " + Format.rate(model.network.outRate)).foregroundStyle(Ink.muted)
                }
                .font(.reading(14)).lineLimit(1)
            }
            row("Termal baskı", .heat) {
                if let p = model.thermal.pressure { Text(p.title).font(.reading(18)).foregroundStyle(p == .nominal ? Ink.text : Ink.pressure(p)) } else { missing }
            }
            row("Sistem gücü", .energy) { if let w = model.power.system { Text(Format.watts(w)).font(.reading(18)) } else { missing } }
            if let b = model.battery {
                row(b.isExternal ? (b.isCharging ? "Pil, şarj oluyor" : "Pil, adaptör bağlı") : "Pil", .energy) {
                    HStack(spacing: 8) {
                        if !b.isExternal, let m = b.minutesToEmpty {
                            Text("≈ " + Format.duration(Double(m) * 60)).font(.reading(13)).foregroundStyle(Ink.muted).help("macOS tahmini")
                        }
                        Text(Format.percent(b.level)).font(.reading(18))
                    }
                }
            }
            row("Açık kalma süresi", .inventory) {
                Text(model.inventory?.bootDate.map { Format.duration(model.now.timeIntervalSince($0)) } ?? "–").font(.reading(16))
            }
        }
        .foregroundStyle(Ink.text)
    }

    private var pressureColor: Color {
        switch model.memory.pressure {
        case .warning: Ink.attention
        case .critical: Ink.critical
        default: Ink.text
        }
    }

    private var missing: some View { Text("Okunamıyor").font(.label).foregroundStyle(Ink.muted) }

    private func row(_ label: String, _ page: Page, @ViewBuilder value: () -> some View) -> some View {
        Button { model.page = page } label: { LedgerRow(label) { value() }.contentShape(Rectangle()) }
            .buttonStyle(RowStyle())
    }
}

/// Quiet hover feedback for clickable ledger rows.
struct RowStyle: ButtonStyle {
    @State private var isHovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background { Ink.sunken.opacity(configuration.isPressed ? 1 : (isHovered ? 0.6 : 0)).padding(.horizontal, -8) }
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

private struct LiveStrip: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        StripRecorder(lanes: [
            model.lane("İşlemci", [(.cpuP, "P"), (.cpuE, "E")]),
            model.lane("GPU", [(.gpu, nil)]),
            model.lane("CPU sıcaklığı", [(.tempCPU, nil)], scale: .temperature),
            model.lane("Sistem gücü", [(.powerSystem, nil)], scale: .automatic(minimum: 10)),
            model.lane("Bellek baskısı", [(.memoryPressure, nil)]),
            model.lane("Ağ", [(.netIn, "↓"), (.netOut, "↑")], scale: .automatic(minimum: 100_000), mirrored: true),
        ], domain: model.liveDomain, step: model.liveStep)
    }
}
