import RasatCore
import SwiftUI

/// A number with a smaller unit.
struct Reading: View {
    var value: String
    var unit = ""
    var size: CGFloat = 28
    var color: Color = Ink.text

    init(_ value: String, _ unit: String = "", size: CGFloat = 28, color: Color = Ink.text) {
        (self.value, self.unit, self.size, self.color) = (value, unit, size, color)
    }

    init(bytes: Double, base: Double = 1024, suffix: String = "", size: CGFloat = 28, color: Color = Ink.text) {
        let p = Format.byteParts(bytes, base: base)
        self.init(p.value, p.unit + suffix, size: size, color: color)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: size * 0.09) {
            Text(value).font(.reading(size)).foregroundStyle(color)
            if !unit.isEmpty { Text(unit).font(.reading(max(11, size * 0.48), .regular)).foregroundStyle(Ink.muted) }
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Marks values that are not direct measurements.
struct ProvenanceTag: View {
    var kind: Provenance
    var body: some View {
        if kind != .measured {
            Text(kind.label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Ink.muted)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Ink.rule))
                .help(kind == .estimated ? "Ölçüm değil, tahmindir." : "Ölçülen değerlerden hesaplanır.")
        }
    }
}

struct Topic<Content: View, Trailing: View>: View {
    var title: String
    var note: String?
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    init(_ title: String, note: String? = nil, @ViewBuilder content: () -> Content, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        (self.title, self.note, self.trailing, self.content) = (title, note, trailing(), content())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.text)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 12)
                    trailing
                }
                if let note {
                    Text(note).font(.label).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 680, alignment: .leading)
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// Label and value separated by a hairline.
struct LedgerRow<Value: View>: View {
    var label: String
    var provenance: Provenance = .measured
    var help: String?
    @ViewBuilder var value: Value

    init(_ label: String, provenance: Provenance = .measured, help: String? = nil, @ViewBuilder value: () -> Value) {
        (self.label, self.provenance, self.help, self.value) = (label, provenance, help, value())
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label).font(.label).foregroundStyle(Ink.muted)
                ProvenanceTag(kind: provenance)
                Spacer(minLength: 12)
                value
            }
            .padding(.vertical, 7)
            Rectangle().fill(Ink.rule).frame(height: 1)
        }
        .help(help ?? "")
        .accessibilityElement(children: .combine)
    }
}

extension LedgerRow where Value == Text {
    init(_ label: String, _ text: String, provenance: Provenance = .measured, help: String? = nil) {
        self.init(label, provenance: provenance, help: help) {
            Text(text).font(.reading(14)).foregroundStyle(Ink.text)
        }
    }
}

struct Plate: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content.padding(padding).background(Ink.plate, in: RoundedRectangle(cornerRadius: 10))
    }
}

extension View {
    func plate(_ padding: CGFloat = 16) -> some View { modifier(Plate(padding: padding)) }
}

struct Meter: View {
    var fraction: Double
    var color: Color
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { g in
            RoundedRectangle(cornerRadius: 2).fill(Ink.sunken)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2).fill(color).frame(width: g.size.width * min(1, max(0, fraction)))
                }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Proportional segments with a legend. Used for memory, storage and power composition.
struct Composition: View {
    struct Part: Identifiable {
        var label: String
        var value: Double
        var color: Color
        var help: String = ""
        var id: String { label }
    }

    var parts: [Part]
    var total: Double
    var format: (Double) -> String
    var height: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(parts.filter { $0.value / max(total, 1) > 0.002 }) { part in
                        Rectangle().fill(part.color)
                            .frame(width: max(2, (g.size.width - CGFloat(parts.count) * 2) * part.value / max(total, 1)))
                            .help("\(part.label): \(format(part.value))")
                    }
                    Spacer(minLength: 0)
                }
                .background(Ink.sunken)
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .frame(height: height)
            .accessibilityHidden(true)
            FlowLayout(spacing: 20, lineSpacing: 10) {
                ForEach(parts) { part in
                    HStack(alignment: .top, spacing: 7) {
                        RoundedRectangle(cornerRadius: 2).fill(part.color).frame(width: 9, height: 9).padding(.top, 3)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(part.label).font(.label).foregroundStyle(Ink.muted)
                            Text(format(part.value)).font(.reading(16)).foregroundStyle(Ink.text)
                        }
                    }
                    .help(part.help)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// Wraps children onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 12
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, point) in zip(subviews, arrange(bounds.width, subviews).points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let s = view.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += line + lineSpacing; line = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            widest = max(widest, x - spacing)
            line = max(line, s.height)
        }
        return (points, CGSize(width: widest, height: y + line))
    }
}

/// Two columns that stack when the window gets narrow.
struct Split<Leading: View, Trailing: View>: View {
    var trailingWidth: CGFloat = 300
    var threshold: CGFloat = 760
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        SplitLayout(trailingWidth: trailingWidth, threshold: threshold) {
            VStack(alignment: .leading, spacing: 0) { leading }
            VStack(alignment: .leading, spacing: 0) { trailing }
        }
    }
}

private struct SplitLayout: Layout {
    var trailingWidth: CGFloat
    var threshold: CGFloat
    private let gap: CGFloat = 36

    private func widths(_ total: CGFloat) -> (CGFloat, CGFloat, isWide: Bool) {
        total >= threshold ? (total - trailingWidth - gap, trailingWidth, true) : (total, total, false)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.replacingUnspecifiedDimensions(by: CGSize(width: threshold, height: 0)).width
        let w = widths(total)
        let a = subviews[0].sizeThatFits(.init(width: w.0, height: nil)).height, b = subviews[1].sizeThatFits(.init(width: w.1, height: nil)).height
        return CGSize(width: total, height: w.isWide ? max(a, b) : a + 28 + b)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let w = widths(bounds.width)
        let height = subviews[0].sizeThatFits(.init(width: w.0, height: nil)).height
        subviews[0].place(at: bounds.origin, proposal: .init(width: w.0, height: nil))
        let second = w.isWide ? CGPoint(x: bounds.minX + w.0 + gap, y: bounds.minY) : CGPoint(x: bounds.minX, y: bounds.minY + height + 28)
        subviews[1].place(at: second, proposal: .init(width: w.1, height: nil))
    }
}

struct EmptyNote: View {
    var symbol: String
    var text: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Ink.muted)
            Text(text).font(.label).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(.vertical, 8)
    }
}

struct PageFrame<Content: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        (self.title, self.subtitle, self.content) = (title, subtitle, content())
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 26, weight: .semibold)).foregroundStyle(Ink.text)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle).font(.system(size: 13)).foregroundStyle(Ink.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                content
            }
            .padding(.horizontal, 28).padding(.top, 12).padding(.bottom, 36)
            .frame(maxWidth: 1240, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(Ink.canvas)
    }
}
