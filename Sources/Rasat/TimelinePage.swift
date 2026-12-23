import RasatCore
import SwiftUI

struct TimelinePage: View {
    enum Span: Double, CaseIterable {
        case hour = 3600, sixHours = 21600, day = 86400, week = 604_800, month = 2_592_000
        var title: String {
            switch self {
            case .hour: "1 saat"
            case .sixHours: "6 saat"
            case .day: "24 saat"
            case .week: "7 gün"
            case .month: "30 gün"
            }
        }
        var step: Double { max(Double(HistoryStore.Tier.best(forSpan: rawValue).seconds), rawValue / 600) }
    }

    @Environment(Observatory.self) private var model
    @State private var span: Span = .hour
    @State private var end = Date()
    @State private var series: [Metric: [HistoryPoint]] = [:]
    @State private var events: [HistoryEvent] = []
    @State private var top: [TopProcess] = []
    @State private var topTime: Double?
    @State private var firstDate: Date?

    var body: some View {
        PageFrame("Zaman Çizelgesi", subtitle: subtitle) {
            HStack(spacing: 14) {
                Picker("Aralık", selection: $span) { ForEach(Span.allCases, id: \.self) { Text($0.title) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Menu("Dışa aktar") {
                    Button("JSON raporu…") { export(.json) }
                    Button("CSV tablosu…") { export(.csv) }
                }
                .fixedSize()
            }
            if series.values.allSatisfy({ $0.count < 2 }) {
                EmptyNote(symbol: "clock", text: "Bu aralık için henüz kayıt yok. Rasat açık kaldıkça, menü çubuğundayken bile, ölçümler burada birikir.")
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    StripRecorder(lanes: lanes, domain: domain, step: span.step, laneHeight: 64, events: events, onScrub: scrub)
                    scrubPanel
                }
                statistics
            }
            Topic("Olaylar", note: "Bir gözlem kuralı ilk kez tetiklendiğinde kaydedilir. Grafikte kesikli çizgiyle görünür.") {
                if events.isEmpty { EmptyNote(symbol: "checkmark", text: "Bu aralıkta kaydedilen olay yok.") }
                VStack(spacing: 0) { ForEach(events.prefix(30)) { EventRow(event: $0) } }
            }
        }
        .task(id: span) {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(span == .hour ? 20 : 60))
            }
        }
    }

    /// Starts at the first record when the archive is younger than the chosen range.
    private var domain: ClosedRange<Double> {
        let t = end.timeIntervalSince1970
        let first = max(t - span.rawValue, (firstDate?.timeIntervalSince1970 ?? 0) - span.step)
        return min(first, t - 600)...t
    }

    private var subtitle: String {
        let base = "İmleci grafiğin üstünde gezdir: tüm ölçümler ve o dakikanın en yoğun süreçleri aynı ana göre okunur."
        guard let firstDate else { return base }
        return base + " İlk kayıt " + firstDate.formatted(.dateTime.locale(Locale(identifier: "tr")).day().month(.wide).hour().minute()) + "."
    }

    private var lanes: [Lane] {
        func lane(_ title: String, _ metrics: [(Metric, String?)], _ scale: Lane.Scale = .percent, mirrored: Bool = false) -> Lane {
            Lane(title: title, traces: metrics.map { .init(metric: $0.0, points: series[$0.0] ?? [], label: $0.1) }, scale: scale, isMirrored: mirrored)
        }
        return [
            lane("İşlemci", [(.cpu, nil)]), lane("GPU", [(.gpu, nil)]),
            lane("CPU sıcaklığı", [(.tempCPU, nil)], .temperature), lane("Termal baskı", [(.thermalPressure, nil)], .level),
            lane("Sistem gücü", [(.powerSystem, nil)], .automatic(minimum: 10)),
            lane("Bellek baskısı", [(.memoryPressure, nil)]), lane("Takas", [(.swap, nil)], .automatic(minimum: 1_073_741_824)),
            lane("Ağ", [(.netIn, "↓"), (.netOut, "↑")], .automatic(minimum: 100_000), mirrored: true),
            lane("Disk", [(.diskRead, "oku"), (.diskWrite, "yaz")], .automatic(minimum: 1_000_000), mirrored: true),
            lane("Pil", [(.battery, nil)]),
        ].filter { $0.traces.contains { !$0.points.isEmpty } }
    }

    private var scrubPanel: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            if let topTime {
                Text(Date(timeIntervalSince1970: topTime), format: .dateTime.locale(Locale(identifier: "tr")).day().month(.abbreviated).hour().minute())
                    .font(.labelStrong).foregroundStyle(Ink.text)
                if top.isEmpty { Text("O dakika için süreç kaydı yok").font(.label).foregroundStyle(Ink.muted) }
                ForEach(top) { p in
                    HStack(spacing: 6) {
                        Text(p.name).font(.label).foregroundStyle(Ink.text).lineLimit(1)
                        Text(Format.percent(p.cpu)).font(.reading(13)).foregroundStyle(Ink.muted)
                    }
                }
            } else {
                Text("Süreçleri görmek için bir ana gel. Süreç kayıtları 7 gün saklanır.").font(.label).foregroundStyle(Ink.muted)
            }
            Spacer()
        }
        .frame(height: 24)
    }

    private var statistics: some View {
        Topic("Aralık özeti") {
            Grid(alignment: .trailing, horizontalSpacing: 28, verticalSpacing: 7) {
                GridRow {
                    Text("Metrik").gridColumnAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    Text("En düşük"); Text("Ortalama"); Text("En yüksek")
                }
                .font(.small).foregroundStyle(Ink.muted)
                ForEach(Metric.allCases.filter { $0 != .thermalPressure }) { metric in
                    if let stats = HistoryStats(series[metric] ?? []) {
                        Rectangle().fill(Ink.rule).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                        GridRow {
                            Text(metric.title).font(.label).foregroundStyle(Ink.muted)
                            Text(metric.format(stats.minimum)); Text(metric.format(stats.average)); Text(metric.format(stats.maximum))
                        }
                        .font(.reading(14)).foregroundStyle(Ink.text)
                    }
                }
            }
            .frame(maxWidth: 720)
        }
    }

    private func load() async {
        let now = Date()
        let from = now.addingTimeInterval(-span.rawValue)
        await model.history.flush()
        let loaded = await model.history.series(Metric.allCases, from: from, to: now)
        let found = await model.history.events(from: from, to: now)
        firstDate = await model.history.firstDate()
        guard !Task.isCancelled else { return }
        (end, series, events) = (now, loaded, found)
    }

    private func scrub(_ time: Double?) {
        guard let time else { topTime = nil; top = []; return }
        // One query per recorded minute, not per pointer movement.
        guard topTime.map({ Int($0 / 60) != Int(time / 60) }) ?? true else { return }
        topTime = time
        Task {
            let found = await model.history.top(near: Date(timeIntervalSince1970: time), tolerance: max(90, span.step))
            if topTime == time { top = found }
        }
    }

    private func export(_ format: ReportFormat) {
        Task { await model.exportReport(format: format, from: end.addingTimeInterval(-span.rawValue), to: end) }
    }
}

struct EventRow: View {
    var event: HistoryEvent
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(event.date, format: .dateTime.locale(Locale(identifier: "tr")).day().month(.abbreviated).hour().minute())
                .font(.reading(12)).foregroundStyle(Ink.muted).frame(width: 92, alignment: .leading)
            Text(event.severity.title).font(.labelStrong).foregroundStyle(Ink.severity(event.severity)).frame(width: 46, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title).font(.system(size: 13)).foregroundStyle(Ink.text)
                Text(event.detail).font(.label).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.rule).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }
}
