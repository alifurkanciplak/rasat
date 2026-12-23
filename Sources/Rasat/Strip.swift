import RasatCore
import SwiftUI

/// One lane of the recorder: one or two traces on a shared scale.
struct Lane: Identifiable {
    struct Trace: Identifiable {
        var metric: Metric
        var points: [HistoryPoint]
        var label: String?
        var id: Metric { metric }
    }

    enum Scale { case percent, automatic(minimum: Double), upTo(Double), temperature, level }

    var title: String
    var traces: [Trace]
    var scale: Scale = .percent
    /// Draws the second trace below the axis, for download and upload.
    var isMirrored = false
    var id: String { title }

    var bounds: ClosedRange<Double> {
        switch scale {
        case .percent: return 0...100
        case .level: return 0...4
        case .upTo(let maximum): return 0...max(maximum, 1)
        case .temperature:
            let low = traces.flatMap(\.points).map(\.minimum).min() ?? 30
            let high = traces.flatMap(\.points).map(\.maximum).max() ?? 60
            return min(25, (low / 10).rounded(.down) * 10)...max(60, (high / 10).rounded(.up) * 10)
        case .automatic(let minimum):
            let high = max(minimum, traces.flatMap(\.points).map(\.maximum).max() ?? 0)
            // Memory is labelled in binary units, so round there and not in powers of ten.
            let unit = traces.first?.metric.unit == .bytes ? 1_073_741_824.0 : 1
            return 0...Self.niceCeiling(high / unit) * unit
        }
    }

    /// 1, 2, 5 steps so that the scale does not twitch with every sample.
    static func niceCeiling(_ value: Double) -> Double {
        guard value > 0 else { return 1 }
        let magnitude = pow(10, floor(log10(value)))
        return [1, 2, 3, 5, 10].map { $0 * magnitude }.first { $0 >= value } ?? value
    }
}

/// Several lanes on one time axis. Moving the pointer reads every lane at the same moment.
struct StripRecorder: View {
    var lanes: [Lane]
    var domain: ClosedRange<Double>
    /// Expected distance between points; larger holes are drawn as gaps instead of straight lines.
    var step: Double
    var laneHeight: CGFloat = 58
    var showsGutter = true
    var events: [HistoryEvent] = []
    var onScrub: ((Double?) -> Void)?

    @State private var cursor: Double?
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    private let gutter: CGFloat = 148
    private let scaleWidth: CGFloat = 54

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if showsGutter {
                    VStack(spacing: 0) { ForEach(lanes) { LaneCaption(lane: $0, cursor: cursor, tolerance: step * 1.75).frame(height: laneHeight) } }
                        .frame(width: gutter)
                }
                plot
                VStack(spacing: 0) {
                    ForEach(lanes) { lane in
                        VStack(alignment: .leading) {
                            Text(scaleLabel(lane, lane.bounds.upperBound))
                            Spacer(minLength: 0)
                            Text(lane.isMirrored ? scaleLabel(lane, lane.bounds.upperBound) : scaleLabel(lane, lane.bounds.lowerBound))
                        }
                        .font(.reading(10, .regular)).foregroundStyle(Ink.muted).lineLimit(1)
                        .padding(.vertical, 3).padding(.leading, 6)
                        .frame(width: scaleWidth, height: laneHeight, alignment: .leading)
                    }
                }
                .accessibilityHidden(true)
            }
            axis.padding(.leading, showsGutter ? gutter : 0).padding(.trailing, scaleWidth)
        }
    }

    private func scaleLabel(_ lane: Lane, _ value: Double) -> String {
        guard let metric = lane.traces.first?.metric else { return "" }
        switch metric.unit {
        case .watts: return Format.number(value, digits: 0) + " W"
        case .megahertz: return Format.number(value / 1000, digits: 0) + " GHz"
        case .bytes: return Format.number(value / 1_073_741_824, digits: 0) + " GB"
        case .bytesPerSecond where value == 0: return "0"
        case .bytesPerSecond: return metric.format(value).replacingOccurrences(of: ",00", with: "").replacingOccurrences(of: ",0 ", with: " ")
        default: return metric.format(value)
        }
    }

    private var plot: some View {
        GeometryReader { g in
            Canvas(rendersAsynchronously: false) { context, size in
                for (i, lane) in lanes.enumerated() {
                    let rect = CGRect(x: 0, y: CGFloat(i) * laneHeight, width: size.width, height: laneHeight)
                    draw(lane, in: rect, context: context)
                }
                for event in events {
                    let x = position(event.date.timeIntervalSince1970, size.width)
                    guard x >= 0, x <= size.width else { continue }
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: 0))
                    line.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(line, with: .color(Ink.severity(event.severity).opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                }
            }
            .overlay { cursorOverlay(g.size) }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    let t = domain.lowerBound + (domain.upperBound - domain.lowerBound) * Double(p.x / max(1, g.size.width))
                    cursor = min(max(t, domain.lowerBound), domain.upperBound)
                case .ended: cursor = nil
                }
                onScrub?(cursor)
            }
        }
        .frame(height: laneHeight * CGFloat(lanes.count))
        .background(Ink.plate)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityElement()
        .accessibilityLabel("Zaman grafiği")
        .accessibilityValue(lanes.map(summary).joined(separator: ". "))
    }

    private func summary(_ lane: Lane) -> String {
        lane.traces.compactMap { trace in
            HistoryStats(trace.points).map {
                "\(trace.metric.title): son \(trace.metric.format(trace.points.last!.average)), en düşük \(trace.metric.format($0.minimum)), en yüksek \(trace.metric.format($0.maximum))"
            }
        }.joined(separator: ", ")
    }

    private func position(_ time: Double, _ width: CGFloat) -> CGFloat {
        CGFloat((time - domain.lowerBound) / (domain.upperBound - domain.lowerBound)) * width
    }

    private func draw(_ lane: Lane, in rect: CGRect, context: GraphicsContext) {
        var separator = Path()
        separator.move(to: CGPoint(x: 0, y: rect.maxY - 0.5))
        separator.addLine(to: CGPoint(x: rect.width, y: rect.maxY - 0.5))
        context.stroke(separator, with: .color(Ink.rule), lineWidth: 1)
        for i in 1..<5 {
            var tick = Path()
            let x = rect.width * CGFloat(i) / 5
            tick.move(to: CGPoint(x: x, y: rect.minY))
            tick.addLine(to: CGPoint(x: x, y: rect.maxY))
            context.stroke(tick, with: .color(Ink.rule.opacity(0.6)), lineWidth: 0.5)
        }

        let bounds = lane.bounds
        let span = max(bounds.upperBound - bounds.lowerBound, .ulpOfOne)
        let inset: CGFloat = 5
        for (index, trace) in lane.traces.enumerated() {
            let flipped = lane.isMirrored && index == 1
            let half = lane.isMirrored ? (rect.height - inset * 2) / 2 : rect.height - inset * 2
            let base = lane.isMirrored ? rect.midY : rect.maxY - inset
            func y(_ v: Double) -> CGFloat {
                let h = CGFloat(min(1, max(0, (v - bounds.lowerBound) / span))) * half
                return flipped ? base + h : base - h
            }
            for run in runs(trace.points) {
                var line = Path(), band = Path()
                for (i, p) in run.enumerated() {
                    let point = CGPoint(x: position(p.time, rect.width), y: y(p.average))
                    if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
                }
                let hasBand = run.contains { $0.maximum > $0.minimum }
                if hasBand {
                    band.move(to: CGPoint(x: position(run[0].time, rect.width), y: y(run[0].maximum)))
                    for p in run.dropFirst() { band.addLine(to: CGPoint(x: position(p.time, rect.width), y: y(p.maximum))) }
                    for p in run.reversed() { band.addLine(to: CGPoint(x: position(p.time, rect.width), y: y(p.minimum))) }
                } else {
                    band = line
                    band.addLine(to: CGPoint(x: position(run.last!.time, rect.width), y: base))
                    band.addLine(to: CGPoint(x: position(run[0].time, rect.width), y: base))
                }
                band.closeSubpath()
                context.fill(band, with: .color(trace.metric.color.opacity(hasBand ? 0.24 : (index == 0 || flipped ? 0.13 : 0))))
                let dash: [CGFloat] = differentiate && index > 0 ? [4, 2] : []
                context.stroke(line, with: .color(trace.metric.color), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round, dash: dash))
            }
        }
    }

    private func runs(_ points: [HistoryPoint]) -> [[HistoryPoint]] {
        var out: [[HistoryPoint]] = []
        for p in points where p.time >= domain.lowerBound - step && p.time <= domain.upperBound + step {
            if let last = out.last?.last, p.time - last.time <= step * 3.5 { out[out.count - 1].append(p) } else { out.append([p]) }
        }
        return out
    }

    @ViewBuilder private func cursorOverlay(_ size: CGSize) -> some View {
        if let cursor {
            let x = position(cursor, size.width)
            Rectangle().fill(Ink.text.opacity(0.65)).frame(width: 1, height: size.height).position(x: x, y: size.height / 2)
            Text(Date(timeIntervalSince1970: cursor), format: timeFormat)
                .font(.reading(11)).foregroundStyle(Ink.canvas)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Ink.text, in: RoundedRectangle(cornerRadius: 3))
                .fixedSize()
                .position(x: min(max(x, 48), size.width - 48), y: 10)
                .allowsHitTesting(false)
        }
    }

    private var span: Double { domain.upperBound - domain.lowerBound }

    private var timeFormat: Date.FormatStyle {
        let base = Date.FormatStyle(locale: Locale(identifier: "tr"))
        if span <= 900 { return base.hour().minute().second() }
        if span <= 90000 { return base.hour().minute() }
        return base.day().month(.abbreviated).hour().minute()
    }

    private var axis: some View {
        HStack(spacing: 0) {
            ForEach(0..<5, id: \.self) { i in
                Text(axisLabel(domain.lowerBound + span * Double(i) / 5))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.reading(10.5, .regular)).foregroundStyle(Ink.muted)
        .padding(.top, 5)
        .accessibilityHidden(true)
    }

    private func axisLabel(_ t: Double) -> String {
        if span <= 240 { return "\(Int((domain.upperBound - t).rounded())) sn önce" }
        if span <= 900 { return "\(Int(((domain.upperBound - t) / 60).rounded())) dk önce" }
        let base = Date.FormatStyle(locale: Locale(identifier: "tr"))
        let style = span <= 90000 ? base.hour().minute() : base.day().month(.abbreviated)
        return Date(timeIntervalSince1970: t).formatted(style)
    }
}

private struct LaneCaption: View {
    var lane: Lane
    var cursor: Double?
    /// How far from a sample the cursor may be and still show it. Half of the gap that breaks the line.
    var tolerance: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(lane.title).font(.label).foregroundStyle(Ink.muted)
            ForEach(lane.traces) { trace in
                HStack(spacing: 5) {
                    if lane.traces.count > 1 {
                        RoundedRectangle(cornerRadius: 1).fill(trace.metric.color).frame(width: 8, height: 3)
                        if let label = trace.label { Text(label).font(.small).foregroundStyle(Ink.muted) }
                    }
                    Text(value(trace)).font(.reading(lane.traces.count > 1 ? 13 : 19)).foregroundStyle(Ink.text).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func value(_ trace: Lane.Trace) -> String {
        guard let cursor else { return trace.points.last.map { trace.metric.format($0.average) } ?? "–" }
        guard let p = trace.points.nearest(to: cursor), abs(p.time - cursor) <= tolerance else { return "–" }
        return trace.metric.format(p.average)
    }
}

extension [HistoryPoint] {
    func nearest(to time: Double) -> HistoryPoint? {
        guard !isEmpty else { return nil }
        var lo = 0, hi = count - 1
        while lo < hi { let mid = (lo + hi) / 2; if self[mid].time < time { lo = mid + 1 } else { hi = mid } }
        if lo > 0, abs(self[lo - 1].time - time) < abs(self[lo].time - time) { lo -= 1 }
        return self[lo]
    }
}
