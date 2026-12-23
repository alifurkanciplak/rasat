import RasatCore
import SwiftUI

struct EnergyPage: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        PageFrame("Enerji", subtitle: subtitle) {
            if let b = model.battery { BatteryFigure(battery: b, systemPower: model.power.system) }
            Topic("Güç nereye gidiyor", note: "Toplam, CPU ve GPU ayrı sensörlerden okunur. \"Diğer\" aradaki farktır: ekran, bellek, SSD, kablosuz ve dönüşüm kayıpları.") {
                PowerSplit()
            }
            Split {
                VStack(alignment: .leading, spacing: 28) {
                    StripRecorder(lanes: [
                        model.lane("Sistem", [(.powerSystem, nil)], scale: .automatic(minimum: 10)),
                        model.lane("CPU ve GPU", [(.powerCPU, "CPU"), (.powerGPU, "GPU")], scale: .automatic(minimum: 5)),
                    ], domain: model.liveDomain, step: model.liveStep, laneHeight: 80)
                    ProcessRanking(title: "Enerji kullanan süreçler", count: 10, value: \.watts) { Format.watts($0) }
                    Text("Çekirdeğin süreçlere yazdığı CPU enerjisidir. Yalnızca senin süreçlerin için okunabilir, ekran ve GPU payını içermez.")
                        .font(.label).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                }
            } trailing: {
                if let b = model.battery { details(b) } else {
                    EmptyNote(symbol: "powerplug", text: "Bu Mac'te pil bulunmuyor. Güç ölçümleri yine de gösterilir.")
                }
            }
        }
    }

    private var subtitle: String {
        guard let b = model.battery else { return "Adaptörle çalışıyor" }
        if b.isExternal {
            let adapter = b.adapterWatts.map { "\(Int($0)) W adaptör bağlı" } ?? "Adaptör bağlı"
            return adapter + (b.isCharging ? ", pil şarj oluyor" : b.isFull ? ", pil dolu" : ", pil şarj olmuyor")
        }
        return "Pille çalışıyor"
    }

    private func details(_ b: BatteryReading) -> some View {
        Topic("Pil ayrıntıları") {
            VStack(spacing: 0) {
                LedgerRow("Sağlık", b.health.map { Format.percent($0, digits: 1) } ?? "–", provenance: .computed,
                          help: "Bugünkü tam şarj kapasitesinin tasarım kapasitesine oranı.")
                LedgerRow("Döngü sayısı", "\(b.cycles.map(String.init) ?? "–") / \(b.designCycles.map(String.init) ?? "–")")
                LedgerRow("Tam şarj kapasitesi", mAh(b.nominal))
                LedgerRow("Tasarım kapasitesi", mAh(b.design))
                LedgerRow("Kalan yük", mAh(b.remaining))
                LedgerRow("Sıcaklık", b.temperature.map { Format.celsius($0, digits: 1) } ?? "–")
                LedgerRow("Voltaj", b.volts.map { Format.number($0, digits: 2) + " V" } ?? "–")
                LedgerRow("Akım", b.amps.map { Format.number($0, digits: 2) + " A" } ?? "–", help: "Eksi değer pilin boşaldığını gösterir.")
                LedgerRow("Pil gücü", b.watts.map(Format.watts) ?? "–", provenance: .computed, help: "Pil denetleyicisi voltaj ve akımı yaklaşık dakikada bir yeniler. Bu yüzden anlık sistem gücünden farklı olabilir.")
                LedgerRow("Adaptör", b.isExternal ? (b.adapterName ?? b.adapterWatts.map { "\(Int($0)) W" } ?? "Bağlı") : "Bağlı değil")
            }
        }
    }

    private func mAh(_ v: Double?) -> String { v.map { Format.count(Int($0)) + " mAh" } ?? "–" }
}

private struct BatteryFigure: View {
    var battery: BatteryReading
    var systemPower: Double?

    var body: some View {
        HStack(alignment: .center, spacing: 28) {
            Reading(Format.percent(battery.level), size: 64)
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 7).fill(Ink.sunken)
                        RoundedRectangle(cornerRadius: 5).fill(color).padding(3)
                            .frame(width: max(14, g.size.width * battery.level / 100))
                        ForEach([20, 50, 80], id: \.self) { mark in
                            Rectangle().fill(Ink.canvas.opacity(0.7)).frame(width: 1).offset(x: g.size.width * CGFloat(mark) / 100)
                        }
                    }
                }
                .frame(height: 34)
                HStack(spacing: 8) {
                    Text(remaining).font(.system(size: 13)).foregroundStyle(Ink.text)
                    if hasEstimate { ProvenanceTag(kind: .estimated) }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var color: Color { battery.level <= 10 ? Ink.critical : battery.level <= 20 ? Ink.attention : Ink.good }
    private var hasEstimate: Bool { battery.isExternal ? battery.isCharging && battery.minutesToFull != nil : battery.minutesToEmpty != nil }

    private var remaining: String {
        if battery.isExternal {
            if battery.isCharging { return battery.minutesToFull.map { "Dolmasına yaklaşık \(Format.duration(Double($0) * 60))" } ?? "Şarj oluyor, süre hesaplanıyor" }
            return battery.isFull ? "Pil dolu" : "Adaptör bağlı, macOS şarjı bekletiyor"
        }
        return battery.minutesToEmpty.map { "Yaklaşık \(Format.duration(Double($0) * 60)) kaldı" } ?? "Kalan süre hesaplanıyor"
    }
}

private struct PowerSplit: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        let p = model.power
        if p.system != nil {
            // The sensors average over different periods, so one instant of each does not add up. Ten seconds of all three does.
            let total = recent(.powerSystem), cpu = recent(.powerCPU), gpu = recent(.powerGPU)
            let scale = max(total, cpu + gpu)
            Composition(parts: [
                .init(label: p.isCPUFloor ? "CPU (en az)" : "CPU", value: cpu, color: Ink.cpu, help: "P ve E kümesi güç hatları"),
                .init(label: "GPU", value: gpu, color: Ink.gpu, help: "GPU sürücüsünün enerji sayacı"),
                .init(label: p.isCPUFloor ? "Diğer (en fazla)" : "Diğer (hesap)", value: max(0, total - cpu - gpu), color: Ink.faint, help: "Toplamdan CPU ve GPU çıkarılarak bulunur"),
            ], total: scale, format: Format.watts, height: 34)
            .overlay(alignment: .bottomTrailing) {
                VStack(alignment: .trailing, spacing: 1) {
                    Text("10 sn ortalaması").font(.label).foregroundStyle(Ink.muted)
                    Reading(Format.watts(total), size: 24)
                }
            }
        } else {
            EmptyNote(symbol: "bolt.slash", text: "Bu Mac'te sistem gücü sensörü okunamıyor.")
        }
    }

    private func recent(_ metric: Metric) -> Double {
        let start = model.now.timeIntervalSince1970 - 10
        let values = (model.live[metric] ?? []).filter { $0.time > start }.map(\.average)
        return values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }
}
