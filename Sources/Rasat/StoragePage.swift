import AppKit
import RasatCore
import SwiftUI

struct StoragePage: View {
    @Environment(Observatory.self) private var model
    @State private var containers: [APFSContainer] = []

    var body: some View {
        PageFrame("Depolama", subtitle: "Rasat hiçbir dosyayı silmez veya değiştirmez. Tarama yalnızca sen başlatınca çalışır.") {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(model.volumes.filter { !$0.isDiskImage }) { VolumeRow(volume: $0) }
                let images = model.volumes.filter(\.isDiskImage)
                if !images.isEmpty {
                    Text("Bağlı disk imajları: " + images.map { "\($0.name) (\(Format.storage($0.capacity)))" }.joined(separator: ", "))
                        .font(.label).foregroundStyle(Ink.muted)
                        .help("Bunlar birer dosyadır. Yerleri zaten bulundukları diskin içinde sayılır.")
                }
            }
            ScanSection()
            Split {
                VStack(alignment: .leading, spacing: 28) {
                    StripRecorder(lanes: [
                        model.lane("Okuma", [(.diskRead, nil)], scale: .automatic(minimum: 1_000_000)),
                        model.lane("Yazma", [(.diskWrite, nil)], scale: .automatic(minimum: 1_000_000)),
                    ], domain: model.liveDomain, step: model.liveStep, laneHeight: 70)
                    if let main = containers.first {
                        Topic("APFS kapsayıcısı", note: "Birimler aynı boş alanı paylaşır. Tek bir birimin boyutu bu yüzden diskin doluluğunu anlatmaz.") {
                            Composition(parts: parts(main), total: main.capacity, format: Format.storage, height: 30)
                        }
                    }
                }
            } trailing: { health }
        }
        .task { containers = await APFSContainer.load() }
    }

    private func parts(_ c: APFSContainer) -> [Composition.Part] {
        let colors = [Ink.disk, Ink.cpu, Ink.memory, Ink.power, Ink.gpu, Ink.heat]
        let roles = ["Data": "Veriler", "System": "Sistem", "VM": "Takas", "Preboot": "Açılış öncesi", "Recovery": "Kurtarma", "Update": "Güncelleme"]
        return c.volumes.enumerated().map { i, v in
            .init(label: roles[v.role] ?? v.name, value: v.used, color: colors[i % colors.count], help: "\(v.id)\(v.isEncrypted ? ", şifreli" : "")")
        } + [.init(label: "Boş", value: c.free, color: Ink.sunken)]
    }

    @ViewBuilder private var health: some View {
        Topic("SSD sağlığı") {
            if let s = model.smart {
                VStack(spacing: 0) {
                    LedgerRow("SMART durumu", s.criticalWarning == 0 ? "Uyarı yok" : "Uyarı kodu \(s.criticalWarning)")
                    LedgerRow("Kullanılan ömür", Format.percent(Double(s.percentUsed)), provenance: .estimated, help: "SSD denetleyicisinin kendi tahmini. %100 garanti ömrü demektir, arıza demek değildir.")
                    LedgerRow("Yedek alan", Format.percent(Double(s.spare)))
                    LedgerRow("Toplam yazılan", Format.storage(s.written))
                    LedgerRow("Toplam okunan", Format.storage(s.read))
                    LedgerRow("Çalışma süresi", "\(Format.count(s.powerOnHours)) saat")
                    LedgerRow("Beklenmedik kapanma", Format.count(s.unsafeShutdowns))
                    LedgerRow("Ortam hatası", Format.count(s.mediaErrors))
                    LedgerRow("Sıcaklık", model.thermal.ssd.map { Format.celsius($0) } ?? Format.celsius(s.temperature))
                }
            } else {
                EmptyNote(symbol: "internaldrive", text: "SMART verisi okunamadı. Harici sürücülerin çoğu bu bilgiyi USB üzerinden vermez.")
            }
        }
    }
}

private struct VolumeRow: View {
    var volume: Volume

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: volume.isRemovable ? "externaldrive" : "internaldrive").foregroundStyle(Ink.muted)
                Text(volume.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.text)
                Text([volume.format, volume.isEncrypted == true ? "şifreli" : nil].compactMap { $0 }.joined(separator: ", ")).font(.label).foregroundStyle(Ink.muted)
                Spacer()
                Reading(bytes: volume.available, base: 1000, size: 24)
                Text("kullanılabilir").font(.label).foregroundStyle(Ink.muted)
            }
            GeometryReader { g in
                HStack(spacing: 0) {
                    Rectangle().fill(volume.available / volume.capacity < 0.07 ? Ink.attention : Ink.disk).frame(width: g.size.width * volume.used / volume.capacity)
                    Rectangle().fill(Ink.disk.opacity(0.35)).frame(width: g.size.width * min(volume.purgeable, volume.free + volume.purgeable) / volume.capacity)
                    Rectangle().fill(Ink.sunken)
                }
            }
            .frame(height: 14).clipShape(RoundedRectangle(cornerRadius: 4)).accessibilityHidden(true)
            HStack(spacing: 18) {
                Text("Toplam \(Format.storage(volume.capacity))")
                Text("Boş \(Format.storage(volume.free))")
                if volume.purgeable > 50_000_000 { Text("Gerektiğinde boşaltılabilir \(Format.storage(volume.purgeable))").help("macOS'un yer açmak için silebileceği önbellek ve anlık görüntüler.") }
            }
            .font(.label).foregroundStyle(Ink.muted)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Scan

private struct ScanSection: View {
    @Environment(Observatory.self) private var model

    var body: some View {
        Topic("Yer analizi", note: note) {
            switch model.scan.state {
            case .idle: EmptyView()
            case .running(let p): progress(p)
            case .failed(let message): EmptyNote(symbol: "lock", text: message + " Sistem Ayarları > Gizlilik ve Güvenlik > Tam Disk Erişimi bölümünden izin verebilirsin.")
            case .done(let result): ScanResultView(result: result, scan: model.scan)
            }
        } trailing: { controls }
    }

    private var note: String? {
        if case .idle = model.scan.state {
            return "Bir konum seç. macOS, Belgeler veya İndirilenler gibi klasörler için senden izin isteyebilir. İzin vermediğin yerler atlanır ve listelenir."
        }
        return nil
    }

    @ViewBuilder private var controls: some View {
        if case .running = model.scan.state {
            Button("Durdur") { model.scan.cancel() }
        } else {
            HStack {
                Button("Ev klasörünü tara") { model.scan.start(NSHomeDirectory(), name: "Ev klasörü") }
                Menu("Başka konum") {
                    Button("Uygulamalar") { model.scan.start("/Applications", name: "Uygulamalar") }
                    Button("Tüm veri birimi") {
                        model.scan.start("/System/Volumes/Data", name: "Veri birimi", expectedBytes: model.systemVolume?.used)
                    }
                    ForEach(model.volumes.filter { $0.path != "/" && !$0.isDiskImage }) { v in
                        Button(v.name) { model.scan.start(v.path, name: v.name, expectedBytes: v.used) }
                    }
                    Divider()
                    Button("Klasör seç…", action: choose)
                }
                .fixedSize()
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Tara"
        if panel.runModal() == .OK, let url = panel.url { model.scan.start(url.path, name: url.lastPathComponent) }
    }

    private func progress(_ p: ScanProgress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let f = p.fraction { ProgressView(value: f) } else { ProgressView().progressViewStyle(.linear) }
            HStack(spacing: 18) {
                Text("\(Format.count(p.files)) dosya"); Text("\(Format.count(p.folders)) klasör"); Text(Format.storage(Double(p.bytes)))
            }
            .font(.reading(14)).foregroundStyle(Ink.text)
            Text(p.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ScanResultView: View {
    enum Tab: String, CaseIterable { case map = "Harita", files = "Büyük dosyalar", types = "Türler", apps = "Uygulamalar", special = "Sanal ve seyrek", notes = "Tarama notları" }
    var result: ScanResult
    var scan: ScanSession
    @State private var tab: Tab = .map

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                Text(scan.targetName).font(.labelStrong).foregroundStyle(Ink.text)
                Reading(bytes: Double(result.allocated), base: 1000, size: 22)
                Text("\(Format.count(result.fileCount)) dosya, \(Format.number(result.duration, digits: 1)) sn").font(.label).foregroundStyle(Ink.muted)
            }
            Picker("Görünüm", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) } }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 720)
            switch tab {
            case .map: map
            case .files: FileList(result: result, files: Array(result.files.prefix(60)))
            case .types: types
            case .apps: apps
            case .special: special
            case .notes: notes
            }
        }
    }

    private var map: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                ForEach(result.ancestors(of: scan.folder), id: \.self) { i in
                    if i != 0 { Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(Ink.muted) }
                    Button(i == 0 ? scan.targetName : result.folders[i].name) { scan.folder = i }
                        .buttonStyle(.plain).font(.label).foregroundStyle(i == scan.folder ? Ink.text : Ink.cpu).lineLimit(1)
                }
                Spacer()
                Button("Finder'da göster") { reveal(result.path(of: scan.folder)) }.buttonStyle(.link).font(.label)
            }
            Treemap(result: result, items: result.items(in: scan.folder), total: Double(result.folders[scan.folder].allocated)) { item in
                switch item.kind {
                case .folder(let i): scan.folder = i
                case .file(let i): reveal(result.path(of: result.files[i]))
                case .smallFiles(let i): reveal(result.path(of: i))
                }
            }
            .frame(height: 380)
            Text("Alan, diskte ayrılan yeri gösterir. Klasöre tıkla ve içine gir, dosyaya tıkla ve Finder'da gör.").font(.small).foregroundStyle(Ink.muted)
        }
    }

    private var types: some View {
        VStack(spacing: 0) {
            ForEach(result.types) { t in
                HStack(spacing: 14) {
                    Text(t.category.title).font(.system(size: 13)).foregroundStyle(Ink.text).frame(width: 180, alignment: .leading)
                    Meter(fraction: Double(t.allocated) / Double(max(1, result.types[0].allocated)), color: t.category.color, height: 10)
                    Text("\(Format.count(t.count)) dosya").font(.reading(13, .regular)).foregroundStyle(Ink.muted).frame(width: 110, alignment: .trailing)
                    Text(Format.storage(Double(t.allocated))).font(.reading(14)).foregroundStyle(Ink.text).frame(width: 80, alignment: .trailing)
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var apps: some View {
        VStack(spacing: 0) {
            if result.apps.isEmpty { EmptyNote(symbol: "app.dashed", text: "Bu konumda uygulama paketi yok. \"Başka konum\" menüsünden Uygulamalar'ı tara.") }
            ForEach(result.apps.prefix(40), id: \.self) { i in
                let path = result.path(of: i)
                Button { reveal(path) } label: {
                    RankRow(name: String(result.folders[i].name.dropLast(4)), icon: IconCache.shared.icon(for: path), value: Format.storage(Double(result.folders[i].allocated))).contentShape(Rectangle())
                }
                .buttonStyle(RowStyle())
            }
            if !result.apps.isEmpty {
                Text("Yalnızca uygulama paketi sayılır. Kitaplık altındaki önbellek ve belgeler dahil değildir.").font(.small).foregroundStyle(Ink.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
        }
    }

    private var special: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Bu dosyaların görünen boyutu ile diskte kapladığı yer farklıdır. Docker ve sanal makine diskleri genelde böyledir: üst sınır görünür, yalnızca yazılan kısım yer tutar.")
                .font(.label).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 680, alignment: .leading)
            if result.specialFiles.isEmpty { EmptyNote(symbol: "opticaldisc", text: "Seyrek dosya veya sanal disk bulunmadı.") }
            FileList(result: result, files: Array(result.specialFiles.prefix(40)), showsLogical: true)
        }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerRow("Görünen boyutların toplamı", Format.storage(Double(result.logical)))
            LedgerRow("Diskte ayrılan", Format.storage(Double(result.allocated)))
            LedgerRow("APFS klonlarıyla paylaşılan", Format.storage(Double(result.cloneSavings)), provenance: .computed, help: "Kopyalar aynı blokları paylaşır. İlk kopya sayılır, diğerleri yalnızca kendilerine ait bloklarla eklenir.")
            LedgerRow("Tekrar sayılmayan sabit bağlantı", Format.count(result.hardLinkDuplicates))
            LedgerRow("İzlenmeyen sembolik bağlantı", Format.count(result.symlinks))
            LedgerRow("Yalnızca bulutta olan dosya", "\(Format.count(result.cloudOnlyFiles)), \(Format.storage(Double(result.cloudOnlyBytes)))")
            LedgerRow("Atlanan bağlı birim", Format.count(result.skippedMounts))
            LedgerRow("Okunamayan klasör", Format.count(result.denied.count))
            if !result.denied.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(result.denied.prefix(12), id: \.self) { Text($0).font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.middle) }
                    if result.denied.count > 12 { Text("ve \(result.denied.count - 12) klasör daha").font(.small).foregroundStyle(Ink.muted) }
                }
                .padding(.top, 10)
            }
        }
        .frame(maxWidth: 680)
    }
}

@MainActor private func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

private struct FileList: View {
    var result: ScanResult
    var files: [ScannedFile]
    var showsLogical = false

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(files) { f in
                Button { reveal(result.path(of: f)) } label: {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 2).fill(f.category.color).frame(width: 4, height: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(f.name).font(.system(size: 13)).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
                            Text(result.path(of: f.folder)).font(.small).foregroundStyle(Ink.muted).lineLimit(1).truncationMode(.head)
                        }
                        Spacer(minLength: 16)
                        if showsLogical { Text("görünen \(Format.storage(Double(f.logical)))").font(.reading(13, .regular)).foregroundStyle(Ink.muted) }
                        if let r = f.reclaimable, r < f.allocated / 2, !f.isSparse {
                            Text("silinirse \(Format.storage(Double(r)))").font(.reading(12, .regular)).foregroundStyle(Ink.muted)
                                .help("Blokların çoğu başka bir APFS kopyasıyla veya anlık görüntüyle paylaşılıyor.")
                        }
                        Text(Format.storage(Double(f.allocated))).font(.reading(15)).foregroundStyle(Ink.text).frame(width: 76, alignment: .trailing)
                    }
                    .padding(.vertical, 5).contentShape(Rectangle())
                }
                .buttonStyle(RowStyle())
                .accessibilityHint("Finder'da gösterir")
            }
        }
    }
}

extension FileCategory {
    var color: Color {
        switch self {
        case .video: Ink.gpu
        case .image: Ink.efficiency
        case .audio: Ink.upload
        case .document: Ink.cpu
        case .archive: Ink.power
        case .code: Ink.memory
        case .app: Ink.network
        case .diskImage: Ink.heat
        case .database: Ink.disk
        case .other: Ink.faint
        }
    }
}

// MARK: Treemap

struct Treemap: View {
    var result: ScanResult
    var items: [ScanResult.Item]
    var total: Double
    var onOpen: (ScanResult.Item) -> Void
    @State private var hovered: Int?

    var body: some View {
        GeometryReader { g in
            let shown = Array(items.prefix(80))
            let rects = Squarify.layout(shown.map { Double($0.allocated) }, in: CGRect(origin: .zero, size: g.size))
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for (i, r) in rects.enumerated() { draw(shown[i], r.insetBy(dx: 1, dy: 1), i == hovered, context) }
                }
                if let hovered, hovered < rects.count { tooltip(shown[hovered], rects[hovered], g.size) }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase { hovered = rects.firstIndex { $0.contains(p) } } else { hovered = nil }
            }
            .gesture(SpatialTapGesture().onEnded { tap in
                if let i = rects.firstIndex(where: { $0.contains(tap.location) }) { hovered = nil; onOpen(shown[i]) }
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Yer haritası")
            .accessibilityChildren {
                ForEach(shown.prefix(20)) { item in
                    Button("\(item.name), \(Format.storage(Double(item.allocated)))") { onOpen(item) }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func draw(_ item: ScanResult.Item, _ r: CGRect, _ isHovered: Bool, _ context: GraphicsContext) {
        guard r.width > 0.5, r.height > 0.5 else { return }
        let isFolder = if case .folder = item.kind { true } else { false }
        let color = isFolder ? Ink.disk : (item.category?.color ?? Ink.faint)
        let shape = Path(roundedRect: r, cornerRadius: min(4, r.width / 4))
        context.fill(shape, with: .color(color.opacity(isFolder ? 0.22 : 0.38)))
        context.stroke(shape, with: .color(isHovered ? Ink.text : color.opacity(0.55)), lineWidth: isHovered ? 2 : 1)
        // Large folders preview what is inside them.
        if case .folder(let index) = item.kind, r.width > 110, r.height > 100 {
            let area = CGRect(x: r.minX + 6, y: r.minY + 42, width: r.width - 12, height: r.height - 48)
            // Skip wrappers such as an app's "Contents", which would only draw one empty box.
            var children = result.items(in: index)
            while children.count == 1, case .folder(let inner) = children[0].kind { children = result.items(in: inner) }
            children = Array(children.prefix(24))
            for (child, frame) in zip(children, Squarify.layout(children.map { Double($0.allocated) }, in: area)) where frame.width > 3 && frame.height > 3 {
                let tile = Path(roundedRect: frame.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 2)
                context.fill(tile, with: .color((child.category?.color ?? Ink.disk).opacity(child.category == nil ? 0.20 : 0.42)))
            }
        }
        guard r.width > 54, r.height > 34 else { return }
        let inner = context
        inner.draw(Text(Self.fit(item.name, r.width - 14)).font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.text), at: CGPoint(x: r.minX + 8, y: r.minY + 7), anchor: .topLeading)
        inner.draw(Text(Format.storage(Double(item.allocated))).font(.reading(12, .regular)).foregroundStyle(Ink.text.opacity(0.8)), at: CGPoint(x: r.minX + 8, y: r.minY + 23), anchor: .topLeading)
    }

    /// Shortens a label to the approximate number of characters that fit.
    static func fit(_ text: String, _ width: CGFloat) -> String {
        let text = text.hasSuffix(".app") ? String(text.dropLast(4)) : text
        let count = max(1, Int(width / 7))
        return text.count <= count ? text : text.prefix(max(1, count - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private func tooltip(_ item: ScanResult.Item, _ r: CGRect, _ size: CGSize) -> some View {
        Text("\(item.name)   \(Format.storage(Double(item.allocated)))   \(Format.percent(Double(item.allocated) / max(1, total) * 100, digits: 1))")
            .font(.reading(12)).foregroundStyle(Ink.canvas)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Ink.text, in: RoundedRectangle(cornerRadius: 4))
            .fixedSize()
            .position(x: min(max(r.midX, 130), max(130, size.width - 130)), y: r.minY > 30 ? r.minY - 12 : min(r.maxY + 14, size.height - 14))
            .allowsHitTesting(false)
    }
}

/// Squarified treemap: rows are filled while they improve the worst aspect ratio.
enum Squarify {
    static func layout(_ values: [Double], in rect: CGRect) -> [CGRect] {
        let total = values.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else { return [] }
        let areas = values.map { $0 / total * Double(rect.width * rect.height) }
        var out: [CGRect] = [], free = rect, start = 0
        while start < areas.count {
            let side = Double(min(free.width, free.height))
            guard side > 0 else { out += Array(repeating: .zero, count: areas.count - start); break }
            var end = start + 1, sum = areas[start]
            func worst(_ sum: Double, _ high: Double, _ low: Double) -> Double { max(side * side * high / (sum * sum), sum * sum / (side * side * low)) }
            while end < areas.count, areas[end] > 0,
                  worst(sum + areas[end], areas[start], areas[end]) <= worst(sum, areas[start], areas[end - 1]) { sum += areas[end]; end += 1 }
            let thickness = CGFloat(sum / side)
            var offset: CGFloat = 0
            for i in start..<end {
                let length = CGFloat(areas[i] / sum * side)
                out.append(free.width >= free.height ? CGRect(x: free.minX, y: free.minY + offset, width: thickness, height: length)
                                                     : CGRect(x: free.minX + offset, y: free.minY, width: length, height: thickness))
                offset += length
            }
            if free.width >= free.height { free.origin.x += thickness; free.size.width = max(0, free.width - thickness) }
            else { free.origin.y += thickness; free.size.height = max(0, free.height - thickness) }
            start = end
        }
        return out
    }
}
