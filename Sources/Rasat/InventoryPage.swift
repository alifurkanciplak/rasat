import AppKit
import RasatCore
import SwiftUI

struct InventoryPage: View {
    @Environment(Observatory.self) private var model
    @State private var showsPrivate = false

    var body: some View {
        PageFrame("Donanım", subtitle: model.inventory?.marketingName) {
            if let inventory = model.inventory {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 40, alignment: .topLeading)], alignment: .leading, spacing: 30) {
                    ForEach(inventory.sections) { section in
                        Topic(section.title) {
                            VStack(spacing: 0) {
                                if section.items.isEmpty { Text("Bağlı aygıt yok").font(.label).foregroundStyle(Ink.muted).frame(maxWidth: .infinity, alignment: .leading) }
                                ForEach(section.items) { item in
                                    if item.isPrivate {
                                        LedgerRow(item.label) {
                                            Button(showsPrivate ? item.value : "Göster") { showsPrivate.toggle() }.buttonStyle(.link).font(.reading(14))
                                        }
                                    } else { LedgerRow(item.label, item.value) }
                                }
                            }
                        }
                    }
                    Topic("Ekranlar") {
                        VStack(spacing: 0) { ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { LedgerRow($1.localizedName, describe($1)) } }
                    }
                }
            }
            if let c = model.capabilities { CapabilityTable(capabilities: c, thermal: model.thermal, hasBattery: model.battery != nil) }
        }
    }

    private func describe(_ s: NSScreen) -> String {
        let scale = s.backingScaleFactor
        return "\(Int(s.frame.width * scale)) × \(Int(s.frame.height * scale)), \(Int(scale))x, \(s.maximumFramesPerSecond) Hz"
    }
}

/// Says plainly what this Mac exposes, how it is read, and what is not available.
private struct CapabilityTable: View {
    var capabilities: Capabilities
    var thermal: ThermalReading
    var hasBattery: Bool

    private struct Row: Identifiable { var id: String; var source: String; var isAvailable: Bool; var note: String }

    private var rows: [Row] {
        [
            Row(id: "CPU ve çekirdek kullanımı", source: "Mach host_processor_info", isAvailable: true, note: "Açık API"),
            Row(id: "Bellek ve bellek baskısı", source: "host_statistics64, sysctl", isAvailable: true, note: "Açık API"),
            Row(id: "Çekirdek ve GPU hızı", source: "IOReport", isAvailable: capabilities.frequency, note: "Belgelenmemiş; macOS güncellemesiyle değişebilir"),
            Row(id: "GPU kullanımı", source: "IOAccelerator", isAvailable: capabilities.gpu, note: "Toplam değer. Çekirdek başına GPU verisi yok"),
            Row(id: "Sıcaklık sensörleri", source: "SMC ve HID", isAvailable: capabilities.temperatureSensors > 0,
                note: capabilities.mappedSensors ? "\(capabilities.temperatureSensors) sensör, M4 eşlemesi doğrulandı" : "\(capabilities.temperatureSensors) sensör, bu çip için eşleme doğrulanmadı"),
            Row(id: "Sistem gücü", source: "SMC PSTR", isAvailable: capabilities.smcSystemPower, note: "Belgelenmemiş"),
            Row(id: "CPU gücü", source: "SMC PP0b + PPbb", isAvailable: capabilities.cpuRails, note: capabilities.cpuRails ? "Yük testiyle eşlendi. Ağır yükte P sensörü doyar, değer alt sınır olur" : "Bu modelde doğrulanmadı"),
            Row(id: "Fan hızı", source: "SMC", isAvailable: capabilities.hasFans, note: capabilities.hasFans ? "" : "Bu Mac'te fan yok"),
            Row(id: "SSD SMART", source: "IONVMeSMART", isAvailable: capabilities.smart, note: "Yalnızca dahili sürücü"),
            Row(id: "Pil", source: "AppleSmartBattery", isAvailable: hasBattery, note: ""),
            Row(id: "Süreç başına ağ", source: "nettop", isAvailable: true, note: "Yalnızca Ağ sayfası açıkken"),
            Row(id: "Başka kullanıcıların süreçleri", source: "ps", isAvailable: true, note: "CPU ve bellek var; güç, disk ve iş parçacığı yok"),
        ]
    }

    var body: some View {
        Topic("Neler ölçülebiliyor", note: "Rasat yönetici parolası istemez ve sistem güvenliğini değiştirmez. Okunamayan değer yerine tahmin gösterilmez.") {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                ForEach(rows) { r in
                    GridRow {
                        Image(systemName: r.isAvailable ? "checkmark" : "minus").foregroundStyle(r.isAvailable ? Ink.good : Ink.muted)
                            .accessibilityLabel(r.isAvailable ? "Var" : "Yok")
                        Text(r.id).font(.system(size: 13)).foregroundStyle(Ink.text)
                        Text(r.source).font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted)
                        Text(r.note).font(.label).foregroundStyle(Ink.muted).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Rectangle().fill(Ink.rule).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                }
            }
        }
    }
}
