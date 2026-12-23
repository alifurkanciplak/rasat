import RasatCore
import SwiftUI

struct InsightsPage: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        PageFrame("Gözlemler", subtitle: "Her gözlem ölçülen değeri söyler. Nedenler olasılıktır, kesin teşhis değildir. Hesaplama yalnızca bu Mac'te yapılır.") {
            let findings = model.report?.findings ?? []
            if findings.isEmpty {
                EmptyNote(symbol: "checkmark.circle", text: "Şu anda eşik aşan bir ölçüm yok. Aşağıda kontrol edilen her kural ve baktığı son değer listelenir.")
            } else {
                VStack(spacing: 14) { ForEach(findings) { FindingView(finding: $0) } }
            }
            Topic("Kontrol edilen kurallar", note: "10 saniyede bir değerlendirilir.") {
                VStack(spacing: 0) { ForEach(model.report?.checks ?? []) { CheckRow(check: $0) } }
            } trailing: {
                SettingsLink { Text("Eşikleri düzenle") }.buttonStyle(.link).font(.label)
            }
        }
    }
}

private struct FindingView: View {
    @Environment(Observatory.self) private var model
    var finding: Finding

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: finding.severity == .critical ? "exclamationmark.octagon.fill" : finding.severity == .attention ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .foregroundStyle(Ink.severity(finding.severity))
                    .accessibilityLabel(finding.severity.title)
                Text(finding.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Ink.text)
                Spacer()
                Text(finding.certainty.label).font(.label).foregroundStyle(Ink.muted)
                    .help(finding.certainty == .direct ? "Gözlem doğrudan sistemin bildirdiği değere dayanır." : "Gözlem birkaç ölçümün birlikte yorumlanmasına dayanır ve yanılabilir.")
            }
            Text(finding.observation).font(.system(size: 13)).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 36) {
                column("Olası nedenler", finding.causes)
                column("Ne yapabilirsin", [finding.advice])
            }
            if let page { Button("\(page.title) sayfasını aç") { model.page = page }.controlSize(.small) }
        }
        .plate(18)
    }

    private var page: Page? {
        switch finding.rule {
        case .thermalPressure: .heat
        case .throttling, .processCPU, .cpuSaturation, .unusual: .processor
        case .memoryPressure, .swapGrowth, .memoryGrowth: .memory
        case .diskSpace, .ssdHealth: .storage
        case .batteryHealth, .batteryDrain, .batteryHeat: .energy
        }
    }

    private func column(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.labelStrong).foregroundStyle(Ink.muted)
            ForEach(lines, id: \.self) { Text($0).font(.system(size: 13)).foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: 380, alignment: .leading)
    }
}

private struct CheckRow: View {
    var check: RuleStatus

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 16).accessibilityLabel(stateName)
            Text(check.rule.title).font(.system(size: 13)).foregroundStyle(Ink.text).frame(width: 250, alignment: .leading)
            Text(check.evidence).font(.reading(13, .regular)).foregroundStyle(Ink.muted).lineLimit(2)
            Spacer()
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.rule).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch check.state {
        case .clear: "checkmark"
        case .active: "exclamationmark.triangle.fill"
        case .waiting: "hourglass"
        case .unavailable: "questionmark"
        case .disabled: "minus"
        }
    }

    private var stateName: String {
        switch check.state {
        case .clear: "Sorun yok"
        case .active: "Etkin"
        case .waiting: "Veri bekleniyor"
        case .unavailable: "Okunamıyor"
        case .disabled: "Kapalı"
        }
    }

    private var color: Color { check.state == .clear ? Ink.good : check.state == .active ? Ink.attention : Ink.muted }
}
