import RasatCore
import SwiftUI

struct NetworkPage: View {
    @Environment(Observatory.self) private var model
    @State private var traffic: [ProcessNetwork] = []
    @State private var showsAddresses = true

    var body: some View {
        let n = model.network
        PageFrame("Ağ", subtitle: "Toplamlar yalnızca fiziksel arayüzleri sayar. VPN trafiği zaten bunların içinden geçer.") {
            HStack(alignment: .top, spacing: 44) {
                figure("İndirme", Reading(bytes: n.inRate, base: 1000, suffix: "/sn", size: 34, color: Ink.network))
                figure("Yükleme", Reading(bytes: n.outRate, base: 1000, suffix: "/sn", size: 34, color: Ink.upload))
                figure("Bu oturumda alınan", Reading(bytes: n.sessionIn, base: 1000, size: 22))
                figure("Bu oturumda gönderilen", Reading(bytes: n.sessionOut, base: 1000, size: 22))
            }
            StripRecorder(lanes: [model.lane("Trafik", [(.netIn, "↓"), (.netOut, "↑")], scale: .automatic(minimum: 100_000), mirrored: true)],
                          domain: model.liveDomain, step: model.liveStep, laneHeight: 170)
            Split {
                Topic("Süreç başına trafik", note: "macOS'un nettop aracından okunur ve yalnızca bu sayfa açıkken çalışır. Toplamlar, süreçlerin açık bağlantılarına aittir.") {
                    trafficTable
                }
            } trailing: {
                VStack(alignment: .leading, spacing: 28) {
                    connection
                    if let w = n.wifi { wifi(w) }
                }
            }
            Topic("Arayüzler") {
                VStack(spacing: 0) { ForEach(n.interfaces) { InterfaceRow(interface: $0, showsAddresses: showsAddresses) } }
            } trailing: {
                Toggle("Adresleri göster", isOn: $showsAddresses).toggleStyle(.switch).controlSize(.small)
            }
        }
        .task { for await table in ProcessTraffic.stream() { traffic = table } }
    }

    private var trafficTable: some View {
        let rows = traffic.filter { $0.totalIn + $0.totalOut > 0 }
            .sorted { ($0.inRate + $0.outRate, $0.totalIn + $0.totalOut) > ($1.inRate + $1.outRate, $1.totalIn + $1.totalOut) }.prefix(12)
        let byPID = Dictionary(model.processes.map { ($0.pid, $0) }) { a, _ in a }
        return Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 7) {
            GridRow {
                Text("Süreç").gridColumnAlignment(.leading)
                Text("İndirme"); Text("Yükleme"); Text("Toplam ↓"); Text("Toplam ↑")
            }
            .font(.small).foregroundStyle(Ink.muted)
            if rows.isEmpty {
                GridRow { Text("İlk ölçüm bekleniyor").font(.label).foregroundStyle(Ink.muted).gridCellColumns(5).frame(maxWidth: .infinity, alignment: .leading) }
            }
            ForEach(Array(rows)) { r in
                Rectangle().fill(Ink.rule).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                GridRow {
                    HStack(spacing: 8) {
                        Image(nsImage: byPID[r.pid].map(IconCache.shared.icon(for:)) ?? IconCache.shared.icon(for: "")).resizable().frame(width: 16, height: 16)
                        Text(byPID[r.pid]?.name ?? r.name).font(.label).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(r.inRate > 0 ? Format.rate(r.inRate) : "–")
                    Text(r.outRate > 0 ? Format.rate(r.outRate) : "–")
                    Text(Format.storage(r.totalIn)).foregroundStyle(Ink.muted)
                    Text(Format.storage(r.totalOut)).foregroundStyle(Ink.muted)
                }
                .font(.reading(13)).foregroundStyle(Ink.text)
            }
        }
    }

    private var connection: some View {
        Topic("Bağlantı") {
            VStack(spacing: 0) {
                let primary = model.network.interfaces.first { $0.isPrimary }
                LedgerRow("Etkin arayüz", primary.map { "\($0.title) (\($0.id))" } ?? "Bağlantı yok")
                LedgerRow("Yönlendirici", showsAddresses ? model.network.router ?? "–" : "•••")
                LedgerRow("DNS", showsAddresses ? (model.network.dns.isEmpty ? "–" : model.network.dns.prefix(2).joined(separator: ", ")) : "•••")
            }
        }
    }

    private func wifi(_ w: NetworkReading.WiFi) -> some View {
        Topic("Wi‑Fi") {
            VStack(spacing: 0) {
                LedgerRow("Sinyal", "\(w.rssi) dBm, \(quality(w.rssi))", help: "−50 dBm ve üstü çok güçlü, −75 dBm altı zayıf kabul edilir.")
                LedgerRow("Gürültü", "\(w.noise) dBm")
                LedgerRow("Bağlantı hızı", "\(Format.number(w.linkRate, digits: 0)) Mb/sn", help: "Erişim noktasıyla anlaşılan hız. Gerçek internet hızı değildir.")
                LedgerRow("Kanal", "\(w.channel), \(w.band), \(w.width)")
                LedgerRow("Standart", w.standard)
            }
        }
    }

    private func quality(_ rssi: Int) -> String { rssi >= -55 ? "çok güçlü" : rssi >= -67 ? "iyi" : rssi >= -75 ? "orta" : "zayıf" }

    private func figure(_ label: String, _ reading: Reading) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.label).foregroundStyle(Ink.muted)
            reading.frame(height: 40, alignment: .bottom)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct InterfaceRow: View {
    var interface: NetworkInterface
    var showsAddresses: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Circle().fill(interface.isUp ? Ink.good : Ink.faint).frame(width: 7, height: 7).accessibilityLabel(interface.isUp ? "Bağlı" : "Bağlı değil")
            VStack(alignment: .leading, spacing: 2) {
                Text(interface.title).font(.system(size: 13)).foregroundStyle(Ink.text)
                Text("\(interface.id), MTU \(interface.mtu)" + (interface.errors > 0 ? ", \(Int(interface.errors)) hata" : "")).font(.small).foregroundStyle(Ink.muted)
            }
            .frame(width: 220, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(showsAddresses ? interface.addresses : [], id: \.self) { Text($0).font(.system(size: 11, design: .monospaced)).textSelection(.enabled) }
                if interface.addresses.isEmpty { Text("Adres yok").font(.label) }
            }
            .foregroundStyle(Ink.muted)
            Spacer()
            Text("↓ \(Format.rate(interface.inRate))   ↑ \(Format.rate(interface.outRate))").font(.reading(13)).foregroundStyle(interface.isUp ? Ink.text : Ink.muted)
        }
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.rule).frame(height: 1) }
    }
}
