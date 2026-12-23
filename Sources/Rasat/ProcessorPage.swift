import RasatCore
import SwiftUI

struct ProcessorPage: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        PageFrame("İşlemci ve GPU", subtitle: subtitle) {
            Split {
                VStack(alignment: .leading, spacing: 28) {
                    Topic("Çekirdek kaydı", note: "Her satır bir çekirdek, sağ kenar şimdi. Koyuluk kullanım oranını gösterir.") { CoreRaster() }
                    StripRecorder(lanes: [
                        model.lane("Toplam CPU", [(.cpu, nil)]),
                        model.lane("GPU", [(.gpu, nil)]),
                        model.lane("Küme hızı", [(.freqP, "P"), (.freqE, "E")], scale: .automatic(minimum: model.capabilities?.maximumFreqP ?? 4000)),
                    ], domain: model.liveDomain, step: model.liveStep)
                    Topic("Hız basamakları", note: "Çekirdekler uyanıkken her frekansta geçirilen süre payı. Düşük basamak az yük demektir, sorun değildir.") {
                        VStack(alignment: .leading, spacing: 18) {
                            FrequencyHistogram(title: "P kümesi", bands: model.cpu.bandsP, color: Ink.cpu)
                            FrequencyHistogram(title: "E kümesi", bands: model.cpu.bandsE, color: Ink.efficiency)
                            if let gpu = model.gpu { FrequencyHistogram(title: "GPU", bands: gpu.bands, color: Ink.gpu) }
                        }
                    }
                }
            } trailing: {
                VStack(alignment: .leading, spacing: 28) {
                    figures
                    ProcessRanking(title: "CPU kullanan süreçler", value: \.cpu) { Format.percent($0, digits: 1) }
                    GPURanking()
                }
            }
        }
    }

    private var subtitle: String {
        let p = model.cpu.cores.filter { $0.kind == .performance }.count, e = model.cpu.cores.count - p
        return "\(model.inventory?.chip ?? "Apple Silicon"): \(p) performans ve \(e) verimlilik çekirdeği, CPU ile ortak belleği kullanan tümleşik GPU"
    }

    private var figures: some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerRow("Kullanıcı", Format.percent(model.cpu.user, digits: 1))
            LedgerRow("Sistem", Format.percent(model.cpu.system, digits: 1))
            LedgerRow("Yük ortalaması", model.cpu.load.map { Format.number($0, digits: 2) }.joined(separator: "  "),
                      help: "1, 5 ve 15 dakikalık ortalama. Çalışan ve sıra bekleyen iş sayısıdır, yüzde değildir.")
            LedgerRow("P hızı", model.cpu.freqP.map(Format.frequency) ?? "Uykuda", provenance: .computed)
            LedgerRow("E hızı", model.cpu.freqE.map(Format.frequency) ?? "Uykuda", provenance: .computed)
            LedgerRow("CPU gücü", model.power.cpuText ?? "Bu modelde okunamıyor", provenance: .computed,
                      help: "P ve E kümesi SMC güç hatlarının toplamı. Hatlar bu modelde yük testiyle eşlendi. P hattının sensörü ağır yükte sınırına ulaşır; o zaman değer \"en az\" olarak gösterilir.")
            LedgerRow("GPU gücü", model.power.gpu.map(Format.watts) ?? "–", help: "GPU sürücüsünün enerji sayacından.")
            LedgerRow("GPU hızı", model.gpu?.megahertz.map(Format.frequency) ?? "Uykuda", provenance: .computed)
            LedgerRow("GPU belleği", model.gpu?.memoryInUse.map { Format.bytes($0) } ?? "–",
                      help: "Birleşik bellekten GPU'nun o an kullandığı miktar. Ayrı bir ekran kartı belleği yoktur.")
        }
    }
}

/// Core usage over time as a heat raster: ten rows, five minutes.
private struct CoreRaster: View {
    @Environment(Observatory.self) private var model
    private let rowHeight: CGFloat = 19

    var body: some View {
        let cores = model.cpu.cores.sorted { ($0.kind.rawValue, $1.indexInCluster) > ($1.kind.rawValue, $0.indexInCluster) }
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                ForEach(cores) { Text($0.name).font(.reading(11)).foregroundStyle(Ink.muted).frame(height: rowHeight) }
            }
            Canvas { context, size in
                let domain = model.liveDomain
                let history = model.coreHistory
                for (i, column) in history.enumerated() where column.time >= domain.lowerBound - 6 {
                    let x = CGFloat((column.time - domain.lowerBound) / (domain.upperBound - domain.lowerBound)) * size.width
                    let next = i + 1 < history.count ? min(history[i + 1].time, column.time + model.liveStep * 2) : column.time + 2
                    let end = CGFloat((next - domain.lowerBound) / (domain.upperBound - domain.lowerBound)) * size.width
                    for (row, core) in cores.enumerated() where core.id < column.usage.count {
                        let rect = CGRect(x: x, y: CGFloat(row) * rowHeight + 1, width: max(1, end - x + 0.4), height: rowHeight - 2)
                        let color = core.kind == .performance ? Ink.cpu : Ink.efficiency
                        context.fill(Path(rect), with: .color(color.opacity(0.05 + 0.95 * column.usage[core.id] / 100)))
                    }
                }
            }
            .frame(height: rowHeight * CGFloat(cores.count))
            .background(Ink.plate).clipShape(RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
            VStack(spacing: 0) {
                ForEach(cores) { core in
                    HStack(spacing: 8) {
                        Text(Format.percent(core.usage)).foregroundStyle(Ink.text).frame(width: 36, alignment: .trailing)
                        Text(core.megahertz.map(Format.frequency) ?? "uykuda").foregroundStyle(Ink.muted).frame(width: 58, alignment: .trailing)
                    }
                    .font(.reading(12)).lineLimit(1).frame(height: rowHeight)
                    .accessibilityElement(children: .combine).accessibilityLabel(core.name)
                }
            }
        }
    }
}

private struct FrequencyHistogram: View {
    var title: String
    var bands: [FrequencyBand]
    var color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.label).foregroundStyle(Ink.muted)
                Spacer()
                if let first = bands.first, let last = bands.last {
                    Text("\(Format.frequency(first.megahertz)) – \(Format.frequency(last.megahertz))").font(.reading(11, .regular)).foregroundStyle(Ink.muted)
                }
            }
            if bands.isEmpty {
                Text("Son ölçümde uykudaydı").font(.label).foregroundStyle(Ink.muted).frame(height: 40)
            } else {
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(bands) { band in
                        Rectangle().fill(color.opacity(band.share > 0 ? 1 : 0.18))
                            .frame(height: max(2, 40 * band.share)).frame(maxWidth: .infinity)
                            .frame(height: 40, alignment: .bottom).contentShape(Rectangle())
                            .help("\(Format.frequency(band.megahertz)): \(Format.percent(band.share * 100, digits: 1))")
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("\(title) hız dağılımı")
                .accessibilityValue(bands.max { $0.share < $1.share }.map { "En çok \(Format.frequency($0.megahertz))" } ?? "")
            }
        }
    }
}

/// The processes with the highest value of one attribute.
struct ProcessRanking: View {
    @Environment(Observatory.self) private var model
    var title: String
    var count = 8
    var value: KeyPath<ProcessReading, Double?>
    var format: (Double) -> String

    var body: some View {
        let top = model.processes.filter { ($0[keyPath: value] ?? 0) > 0 }
            .sorted { $0[keyPath: value]! > $1[keyPath: value]! }.prefix(count)
        Topic(title) {
            VStack(spacing: 0) {
                if top.isEmpty { Text("İkinci ölçüm bekleniyor").font(.label).foregroundStyle(Ink.muted).frame(maxWidth: .infinity, alignment: .leading) }
                ForEach(top) { p in RankRow(name: p.name, icon: IconCache.shared.icon(for: p), value: format(p[keyPath: value]!)) }
            }
        } trailing: {
            Button("Tümü") { model.page = .processes }.buttonStyle(.link).font(.label)
        }
    }
}

struct RankRow: View {
    var name: String
    var icon: NSImage
    var value: String

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit).frame(width: 16, height: 16).accessibilityHidden(true)
            Text(name).font(.label).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(value).font(.reading(13)).foregroundStyle(Ink.text).lineLimit(1)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct GPURanking: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        let byPID = Dictionary(model.processes.map { ($0.pid, $0) }) { a, _ in a }
        let top = model.gpuShare.filter { $0.value >= 0.1 }.sorted { $0.value > $1.value }.prefix(5)
        Topic("GPU kullanan süreçler", note: "Sürücünün bildirdiği GPU süresinin payı.") {
            VStack(spacing: 0) {
                if top.isEmpty { Text("Belirgin GPU kullanımı yok").font(.label).foregroundStyle(Ink.muted).frame(maxWidth: .infinity, alignment: .leading) }
                ForEach(Array(top), id: \.key) { pid, share in
                    let p = byPID[pid]
                    RankRow(name: p?.name ?? "PID \(pid)", icon: p.map(IconCache.shared.icon(for:)) ?? NSImage(), value: Format.percent(share, digits: 1))
                }
            }
        }
    }
}

@MainActor
final class IconCache {
    static let shared = IconCache()
    private var icons: [String: NSImage] = [:]
    private var bundles: [ProcessReading.Key: String] = [:]
    private lazy var generic: NSImage = {
        let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular).applying(.init(hierarchicalColor: .secondaryLabelColor))
        return NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)?.withSymbolConfiguration(configuration) ?? NSImage()
    }()

    /// Falls back to the running application when the executable path names no bundle; Chrome, for example, runs from a temporary clone.
    func icon(for process: ProcessReading) -> NSImage {
        if let path = process.bundlePath { return icon(for: path) }
        if let known = bundles[process.key] { return icon(for: known) }
        let path = NSRunningApplication(processIdentifier: process.pid)?.bundleURL?.path ?? ""
        bundles[process.key] = path
        return icon(for: path)
    }

    func icon(for path: String) -> NSImage {
        guard path.hasSuffix(".app") else { return generic }
        if let icon = icons[path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 16, height: 16)
        icons[path] = icon
        return icon
    }
}
