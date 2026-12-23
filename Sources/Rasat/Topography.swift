import RasatCore
import SwiftUI

/// The machine as a landscape: height is utilisation, colour is measured temperature.
struct Topography: View {
    struct Block {
        var group: Int
        var frame: CGRect      // position on the board, in board units
        var level: Double      // 0...1
        var celsius: Double?
        var tint: SIMD3<Double> // used when the part has no temperature sensor
        var label: String = ""
        var tiles: (Int, Int) = (1, 1)
        var hasShell = false
    }

    struct Group {
        var title: String
        var detail: String
        var page: Page
    }

    var blocks: [Block]
    var groups: [Group]
    var onOpen: (Page) -> Void

    @State private var yaw = -0.44
    @State private var dragStart: Double?
    @State private var hovered: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Level and temperature of every block, flattened. `shown` trails `target` during a transition.
    private var target: [Double] { blocks.flatMap { [$0.level * 100, $0.celsius ?? 0] } }
    @State private var shown: [Double] = []

    /// Eight steps at 20 fps. A display-rate animation of this canvas cost most of the app's CPU time and looked the same.
    private func settle() async {
        let from = shown, to = target
        let isStill = reduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled
        guard from.count == to.count, !isStill, zip(from, to).contains(where: { abs($0 - $1) > 1.5 }) else { shown = to; return }
        for step in 1...8 {
            let t = Double(step) / 8, eased = t * t * (3 - 2 * t)
            shown = zip(from, to).map { $0 + ($1 - $0) * eased }
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { return }
        }
    }

    var body: some View {
        GeometryReader { g in
            let projection = Projection(yaw: yaw, size: g.size)
            let peaks = groups.indices.map { peak($0, projection) }
            let captions = self.captions(in: g.size.width)
            let columns = Self.spread(peaks.map(\.x), widths: captions.map(\.width), in: g.size.width)
            ZStack {
                FieldCanvas(blocks: blocks, projection: projection, hovered: hovered, values: shown)
                ForEach(groups.indices, id: \.self) { i in label(i, captions[i].text, at: columns[i], peak: peaks[i]) }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4).onChanged { value in
                let start = dragStart ?? yaw
                dragStart = start
                yaw = min(-0.2, max(-1.35, start + Double(value.translation.width) * 0.004))
            }.onEnded { _ in dragStart = nil })
        }
        .task(id: target) { await settle() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Çip topografyası")
    }

    /// Centre of the group's tallest roof.
    private func peak(_ i: Int, _ projection: Projection) -> CGPoint {
        let members = blocks.filter { $0.group == i }
        guard let tallest = members.max(by: { $0.level < $1.level }) else { return .zero }
        return projection.point(tallest.frame.midX, tallest.frame.minY + tallest.frame.height * 0.14, max(0.9, tallest.level * Projection.maxHeight))
    }

    /// Caption texts with their widths. Narrow windows drop the clock speed, which the processor page shows as well.
    private func captions(in total: CGFloat) -> [(text: String, width: CGFloat)] {
        func measure(_ short: Bool) -> [(text: String, width: CGFloat)] {
            groups.map { group in
                let parts = group.detail.components(separatedBy: "  ")
                let text = short && parts.count == 3 ? parts[0] + "  " + parts[2] : group.detail
                return (text, CGFloat(max(group.title.count, text.count)) * 6.2 + 8)
            }
        }
        let full = measure(false)
        return full.map(\.width).reduce(CGFloat(6 * groups.count), +) <= total ? full : measure(true)
    }

    /// Moves captions apart horizontally while keeping their left-to-right order, so leader lines never cross.
    static func spread(_ wanted: [CGFloat], widths: [CGFloat], in total: CGFloat) -> [CGFloat] {
        let order = wanted.indices.sorted { wanted[$0] < wanted[$1] }
        var x = wanted
        for (k, i) in order.enumerated() {
            let low = k == 0 ? widths[i] / 2 : x[order[k - 1]] + (widths[order[k - 1]] + widths[i]) / 2 + 6
            x[i] = max(x[i], low)
        }
        for (k, i) in order.enumerated().reversed() {
            let high = k == order.count - 1 ? total - widths[i] / 2 : x[order[k + 1]] - (widths[order[k + 1]] + widths[i]) / 2 - 6
            x[i] = min(x[i], high)
        }
        return x
    }

    private func label(_ i: Int, _ detail: String, at x: CGFloat, peak: CGPoint) -> some View {
        ZStack {
            Path { p in
                p.move(to: CGPoint(x: x, y: 35))
                p.addLine(to: CGPoint(x: x, y: 44))
                p.addLine(to: peak)
            }
            .stroke(hovered == i ? Ink.text : Ink.muted.opacity(0.7), lineWidth: 1)
            .allowsHitTesting(false)
            Circle().fill(Ink.text).frame(width: 4, height: 4).position(peak).allowsHitTesting(false)
            Button { onOpen(groups[i].page) } label: {
                VStack(spacing: 0) {
                    Text(groups[i].title).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.muted)
                    Text(detail).font(.reading(14, .semibold)).foregroundStyle(Ink.text)
                }
                .fixedSize()
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(hovered == i ? Ink.plate : .clear, in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 ? i : (hovered == i ? nil : hovered) }
            .position(x: x, y: 17)
            .accessibilityLabel("\(groups[i].title): \(groups[i].detail)")
            .accessibilityHint("Ayrıntı sayfasını açar")
        }
    }
}

struct Projection {
    static let board = CGSize(width: 112, height: 62)
    static let maxHeight: CGFloat = 26
    /// Sine and cosine of the camera's fixed tilt.
    private static let tilt: (sin: CGFloat, cos: CGFloat) = (0.5, 0.866)
    /// Sine and cosine of the board's rotation.
    let turn: (sin: CGFloat, cos: CGFloat)
    let scale: CGFloat
    let center: CGPoint

    init(yaw: Double, size: CGSize) {
        let r = __sincos_stret(yaw)
        turn = (CGFloat(r.__sinval), CGFloat(r.__cosval))
        let b = Self.board
        let width: CGFloat = b.width * abs(turn.cos) + b.height * abs(turn.sin)
        let depth: CGFloat = (b.width * abs(turn.sin) + b.height * abs(turn.cos)) * Self.tilt.sin
        let labels: CGFloat = 52 // room for the captions above the tallest block
        let vertical: CGFloat = (size.height - labels - 8) / (depth + Self.maxHeight * Self.tilt.cos)
        scale = max(0.5, min((size.width - 16) / width, vertical))
        center = CGPoint(x: size.width / 2, y: size.height - 8 - depth * scale / 2)
    }

    func point(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> CGPoint {
        let px = x - Self.board.width / 2, py = y - Self.board.height / 2
        let rx = px * turn.cos - py * turn.sin, ry = px * turn.sin + py * turn.cos
        return CGPoint(x: center.x + rx * scale, y: center.y + (ry * Self.tilt.sin - z * Self.tilt.cos) * scale)
    }

    func depth(_ r: CGRect) -> CGFloat {
        (r.midX - Self.board.width / 2) * turn.sin + (r.midY - Self.board.height / 2) * turn.cos
    }
}

private struct FieldCanvas: View {
    var blocks: [Topography.Block]
    var projection: Projection
    var hovered: Int?
    var values: [Double]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, _ in
            slab(CGRect(x: 0, y: 0, width: 72, height: 62), context)
            slab(CGRect(x: 77, y: 0, width: 12, height: 62), context)
            slab(CGRect(x: 94, y: 0, width: 18, height: 25), context)
            slab(CGRect(x: 94, y: 30, width: 18, height: 32), context)
            let order = blocks.indices.sorted { projection.depth(blocks[$0].frame) < projection.depth(blocks[$1].frame) }
            for i in order { block(i, context) }
        }
        .accessibilityHidden(true)
    }

    private func quad(_ points: [CGPoint]) -> Path { Path { p in p.addLines(points); p.closeSubpath() } }

    private func corners(_ r: CGRect, _ z: CGFloat) -> [CGPoint] {
        [projection.point(r.minX, r.minY, z), projection.point(r.maxX, r.minY, z),
         projection.point(r.maxX, r.maxY, z), projection.point(r.minX, r.maxY, z)]
    }

    private func slab(_ r: CGRect, _ context: GraphicsContext) {
        let path = quad(corners(r, 0))
        context.fill(path, with: .color(Ink.sunken))
        context.stroke(path, with: .color(Ink.rule), lineWidth: 1)
    }

    private func block(_ i: Int, _ context: GraphicsContext) {
        let b = blocks[i]
        let level = i * 2 < values.count ? values[i * 2] / 100 : b.level
        let celsius = i * 2 + 1 < values.count ? values[i * 2 + 1] : (b.celsius ?? 0)
        let rgb = b.celsius == nil ? b.tint : Ink.heatRGB(celsius)
        let z = max(0.9, CGFloat(min(1, max(0, level))) * Projection.maxHeight)
        let dimmed = hovered != nil && hovered != b.group
        var context = context
        context.opacity = dimmed ? 0.35 : 1

        let floor = corners(b.frame, 0), roof = corners(b.frame, z)
        // Sides that face the viewer. Edge k runs from corner k to corner k+1.
        let normals: [(CGFloat, CGFloat)] = [(0, -1), (1, 0), (0, 1), (-1, 0)]
        for k in 0..<4 {
            let n = normals[k]
            let towardViewer = n.0 * projection.turn.sin + n.1 * projection.turn.cos
            guard towardViewer > 0.01 else { continue }
            let shade = scheme == .dark ? 0.34 + 0.28 * Double(towardViewer) : 0.52 + 0.26 * Double(towardViewer)
            context.fill(quad([floor[k], floor[(k + 1) % 4], roof[(k + 1) % 4], roof[k]]), with: .color(Color(rgb: rgb * shade)))
        }
        context.fill(quad(roof), with: .color(Color(rgb: rgb)))
        context.stroke(quad(roof), with: .color(.white.opacity(scheme == .dark ? 0.28 : 0.55)), lineWidth: 0.75)

        if b.tiles != (1, 1) {
            var grid = Path()
            for c in 1..<max(b.tiles.0, 2) where b.tiles.0 > 1 {
                let x = b.frame.minX + b.frame.width * CGFloat(c) / CGFloat(b.tiles.0)
                grid.move(to: projection.point(x, b.frame.minY, z)); grid.addLine(to: projection.point(x, b.frame.maxY, z))
            }
            for r in 1..<max(b.tiles.1, 2) where b.tiles.1 > 1 {
                let y = b.frame.minY + b.frame.height * CGFloat(r) / CGFloat(b.tiles.1)
                grid.move(to: projection.point(b.frame.minX, y, z)); grid.addLine(to: projection.point(b.frame.maxX, y, z))
            }
            context.stroke(grid, with: .color(.black.opacity(0.22)), lineWidth: 0.75)
        }
        if b.hasShell {
            let top = corners(b.frame, Projection.maxHeight)
            var wire = quad(top)
            for k in 0..<4 { wire.move(to: roof[k]); wire.addLine(to: top[k]) }
            context.stroke(wire, with: .color(Ink.faint), style: StrokeStyle(lineWidth: 0.75, dash: [2, 2]))
        }
        if !b.label.isEmpty {
            let p = projection.point(b.frame.midX, b.frame.midY, z)
            context.draw(Text(b.label).font(.reading(10.5, .bold)).foregroundStyle(.white), at: p)
        }
    }
}
