import RasatCore
import SwiftUI

struct MemoryPage: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        let m = model.memory
        PageFrame("Bellek", subtitle: "\(Format.bytes(m.physical)) birleşik bellek. Boş belleğin az olması normaldir; asıl gösterge bellek baskısıdır.") {
            HStack(alignment: .top, spacing: 44) {
                figure("Bellek baskısı") {
                    Text(m.pressure.title).font(.reading(34)).foregroundStyle(color(m.pressure))
                }
                if let p = m.pressurePercent { figure("Baskı göstergesi") { Reading(Format.percent(p), size: 34) } }
                figure("Kullanılan") { Reading(bytes: m.used, size: 34) }
                figure("Takas") { Reading(bytes: m.swapUsed, size: 34) }
            }
            Topic("Fiziksel bellek dağılımı") {
                Composition(parts: [
                    .init(label: "Uygulama", value: m.app, color: Ink.memory, help: "Uygulamaların kendi verileri."),
                    .init(label: "Sabit (wired)", value: m.wired, color: Ink.cpu, help: "Çekirdek ve sürücüler kullanır. Sıkıştırılamaz, takasa yazılamaz."),
                    .init(label: "Sıkıştırılmış", value: m.compressed, color: Ink.power, help: "Seyrek kullanılan sayfaların sıkıştırılmış hâli."),
                    .init(label: "Önbellek", value: m.cached, color: Ink.faint, help: "Dosya önbelleği. Gerektiğinde hemen geri alınır."),
                    .init(label: "Boş", value: m.free, color: Ink.sunken, help: "Hiçbir amaçla kullanılmayan bellek."),
                ], total: m.physical, format: { Format.bytes($0) }, height: 48)
            }
            Split {
                VStack(alignment: .leading, spacing: 28) {
                    StripRecorder(lanes: [
                        model.lane("Bellek baskısı", [(.memoryPressure, nil)]),
                        model.lane("Kullanılan bellek", [(.memoryUsed, nil)], scale: .upTo(m.physical)),
                        model.lane("Takas", [(.swap, nil)], scale: .automatic(minimum: 1_073_741_824)),
                    ], domain: model.liveDomain, step: model.liveStep, laneHeight: 74)
                    Topic("Sayfa durumları", note: "Etkin ve etkin olmayan sayfalar uygulama belleği ile önbelleğe dağılır. Bu yüzden yukarıdaki dağılımla toplanmaz.") {
                        VStack(spacing: 0) {
                            LedgerRow("Etkin (active)", Format.bytes(m.active))
                            LedgerRow("Etkin olmayan (inactive)", Format.bytes(m.inactive))
                            LedgerRow("Önden okunan (speculative)", Format.bytes(m.speculative))
                            LedgerRow("Atılabilir (purgeable)", Format.bytes(m.purgeable))
                            LedgerRow("Sıkıştırma oranı", m.compressionRatio.map { Format.number($0, digits: 1) + " : 1" } ?? "–", provenance: .computed)
                            LedgerRow("Sıkıştırma hızı", Format.bytes(m.compressionRate) + "/sn", provenance: .computed)
                            LedgerRow("Takastan okuma", Format.bytes(m.swapInRate) + "/sn", provenance: .computed)
                            LedgerRow("Takasa yazma", Format.bytes(m.swapOutRate) + "/sn", provenance: .computed)
                        }
                    }
                }
            } trailing: {
                ProcessRanking(title: "Bellek kullanan süreçler", count: 14, value: \.memory) { Format.bytes($0) }
            }
        }
    }

    private func color(_ p: MemoryReading.Pressure) -> Color {
        switch p {
        case .warning: Ink.attention
        case .critical: Ink.critical
        default: Ink.text
        }
    }

    private func figure(_ label: String, @ViewBuilder _ value: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.label).foregroundStyle(Ink.muted)
            value()
        }
        .accessibilityElement(children: .combine)
    }
}
