import AppKit
import RasatCore
import SwiftUI

enum ProcessFilter: String, CaseIterable {
    case all = "Tümü", apps = "Uygulamalar", mine = "Benim", system = "Sistem", active = "Etkin"

    func accepts(_ p: ProcessReading) -> Bool {
        switch self {
        case .all: true
        case .apps: p.bundlePath != nil && p.uid == getuid()
        case .mine: p.uid == getuid()
        case .system: p.uid != getuid()
        case .active: (p.cpu ?? 0) >= 0.5
        }
    }
}

struct ProcessesPage: View {
    @Environment(Observatory.self) private var model
    @State private var search = ""
    @State private var filter: ProcessFilter = .all
    @State private var selection: ProcessReading.Key?
    @State private var trace: [HistoryPoint] = []

    private var filterPicker: some View {
        Picker("Filtre", selection: $filter) { ForEach(ProcessFilter.allCases, id: \.self) { Text($0.rawValue) } }.labelsHidden()
    }

    var body: some View {
        let rows = model.processes.filter { p in
            filter.accepts(p) && (search.isEmpty || p.name.localizedCaseInsensitiveContains(search) || String(p.pid) == search || p.path.localizedCaseInsensitiveContains(search))
        }
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                // Segments become a menu when the window is too narrow for them.
                ViewThatFits(in: .horizontal) {
                    filterPicker.pickerStyle(.segmented).fixedSize()
                    filterPicker.pickerStyle(.menu).fixedSize()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(rows.count) süreç").font(.reading(13)).foregroundStyle(Ink.muted).lineLimit(1).fixedSize()
                TextField("Ad, PID veya yol ara", text: $search).textFieldStyle(.roundedBorder).frame(width: 200)
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            ProcessTable(rows: rows, selection: $selection)
            if let selected = model.processes.first(where: { $0.key == selection }) {
                Rectangle().fill(Ink.rule).frame(height: 1)
                ProcessDetail(process: selected, trace: trace, domain: model.liveDomain, step: model.liveStep, parent: model.processes.first { $0.pid == selected.parent }?.name)
            } else {
                Text("Ayrıntı için bir süreç seç. Bu liste salt okunurdur; Rasat süreçleri sonlandırmaz.")
                    .font(.label).foregroundStyle(Ink.muted).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.vertical, 9)
            }
        }
        .background(Ink.canvas)
        #if DEBUG
        .task {
            // Lets the snapshot run show the detail panel.
            guard ProcessInfo.processInfo.environment["RASAT_SELECT"] != nil else { return }
            try? await Task.sleep(for: .seconds(1))
            selection = model.processes.first { $0.pid == getpid() }?.key
        }
        #endif
        .onChange(of: selection) { trace = [] }
        .onChange(of: model.processes) {
            guard let cpu = model.processes.first(where: { $0.key == selection })?.cpu else { return }
            let t = model.now.timeIntervalSince1970
            trace.append(HistoryPoint(time: t, average: cpu, minimum: cpu, maximum: cpu))
            trace.removeAll { $0.time < t - Observatory.liveSpan }
        }
    }
}

private struct ProcessDetail: View {
    var process: ProcessReading
    var trace: [HistoryPoint]
    var domain: ClosedRange<Double>
    var step: Double
    var parent: String?

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(nsImage: IconCache.shared.icon(for: process)).resizable().frame(width: 22, height: 22)
                    Text(process.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Ink.text).lineLimit(1)
                }
                Text(process.path.isEmpty ? "Yol okunamıyor" : process.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.muted)
                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                HStack {
                    if !process.path.isEmpty {
                        Button("Finder'da göster") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: process.bundlePath ?? process.path)]) }
                    }
                    Button("PID'yi kopyala") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(String(process.pid), forType: .string)
                    }
                }
                .controlSize(.small)
            }
            .frame(width: 290, alignment: .leading)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                item("Üst süreç", parent.map { "\($0) (\(process.parent))" } ?? "\(process.parent)")
                item("Başlangıç", process.startDate.formatted(.dateTime.locale(Locale(identifier: "tr")).day().month(.abbreviated).hour().minute()))
                item("Güç", process.watts.map(Format.watts) ?? "Okunamıyor")
                item("Disk", process.diskRead.map { "↓ \(Format.rate($0))  ↑ \(Format.rate(process.diskWrite ?? 0))" } ?? "Okunamıyor")
                if !process.isDetailed { item("Kaynak", "ps (başka kullanıcının süreci)") }
            }
            StripRecorder(lanes: [Lane(title: "CPU", traces: [.init(metric: .cpu, points: trace)], scale: .automatic(minimum: 100))],
                          domain: domain, step: step * 1.6, laneHeight: 76, showsGutter: false)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    private func item(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).font(.label).foregroundStyle(Ink.muted)
            Text(value).font(.reading(13)).foregroundStyle(Ink.text).lineLimit(1).fixedSize()
        }
    }
}

/// NSTableView keeps hundreds of rows cheap: only visible cells are updated, in place.
struct ProcessTable: NSViewRepresentable {
    var rows: [ProcessReading]
    @Binding var selection: ProcessReading.Key?

    /// Takes whatever space is offered. The table scrolls sideways when its columns do not fit.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 400, height: 200))
    }

    enum Column: String, CaseIterable {
        case name, pid, cpu, memory, threads, power, state, age, user

        var title: String {
            switch self {
            case .name: "Süreç"
            case .pid: "PID"
            case .cpu: "CPU %"
            case .memory: "Bellek"
            case .threads: "İş parçacığı"
            case .power: "Güç"
            case .state: "Durum"
            case .age: "Çalışma süresi"
            case .user: "Kullanıcı"
            }
        }

        var width: CGFloat {
            switch self {
            case .name: 230
            case .pid, .cpu: 60
            case .memory, .state: 76
            case .threads: 78
            case .power: 64
            case .age, .user: 96
            }
        }

        var isNumeric: Bool {
            switch self {
            case .name, .state, .user: false
            default: true
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.style = .fullWidth
        table.rowHeight = 24
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .clear
        table.gridStyleMask = []
        table.intercellSpacing = NSSize(width: 10, height: 0)
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("Süreç listesi")
        for c in Column.allCases {
            let column = NSTableColumn(identifier: .init(c.rawValue))
            column.title = c.title
            column.width = c.width
            column.minWidth = c == .name ? 160 : 50
            column.sortDescriptorPrototype = NSSortDescriptor(key: c.rawValue, ascending: c == .name || c == .user || c == .pid)
            column.headerCell.alignment = c.isNumeric ? .right : .left
            table.addTableColumn(column)
        }
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.sortDescriptors = [NSSortDescriptor(key: Column.cpu.rawValue, ascending: false)]
        context.coordinator.table = table
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.reload()
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: ProcessTable
        weak var table: NSTableView?
        private var rows: [ProcessReading] = []
        private var users: [UInt32: String] = [:]
        private var isReloading = false

        init(_ parent: ProcessTable) { self.parent = parent }

        func reload() {
            guard let table else { return }
            isReloading = true
            defer { isReloading = false }
            let old = rows
            rows = sorted(parent.rows, by: table.sortDescriptors.first)
            if old.count != rows.count { table.reloadData() } else {
                let visible = table.rows(in: table.visibleRect)
                for row in visible.lowerBound..<min(visible.upperBound, rows.count) {
                    for column in 0..<table.numberOfColumns {
                        if let cell = table.view(atColumn: column, row: row, makeIfNecessary: false) as? Cell {
                            configure(cell, Column.allCases[column], rows[row])
                        }
                    }
                }
            }
            let index = parent.selection.flatMap { key in rows.firstIndex { $0.key == key } }
            if let index { if table.selectedRow != index { table.selectRowIndexes([index], byExtendingSelection: false) } }
            else if table.selectedRow >= 0 { table.deselectAll(nil) }
        }

        private func sorted(_ list: [ProcessReading], by descriptor: NSSortDescriptor?) -> [ProcessReading] {
            guard let key = descriptor?.key, let column = Column(rawValue: key) else { return list }
            let ascending = descriptor!.ascending
            // The PID breaks ties so rows with equal values do not jump around.
            func order<T: Comparable>(_ value: (ProcessReading) -> T) -> [ProcessReading] {
                let keyed: [(ProcessReading, T)] = list.map { ($0, value($0)) }
                let ordered = keyed.sorted { (a: (ProcessReading, T), b: (ProcessReading, T)) -> Bool in
                    if a.1 == b.1 { return a.0.pid < b.0.pid }
                    return ascending ? a.1 < b.1 : a.1 > b.1
                }
                return ordered.map { $0.0 }
            }
            switch column {
            case .name: return order { $0.name.lowercased() }
            case .pid: return order { $0.pid }
            case .cpu: return order { $0.cpu ?? -1 }
            case .memory: return order { $0.memory ?? -1 }
            case .threads: return order { $0.threads ?? -1 }
            case .power: return order { $0.watts ?? -1 }
            case .state: return order { $0.state.title }
            case .age: return order { -$0.key.start }
            case .user: return order { user($0.uid) }
            }
        }

        private func user(_ uid: UInt32) -> String {
            if let name = users[uid] { return name }
            let name = getpwuid(uid).map { String(cString: $0.pointee.pw_name) } ?? String(uid)
            users[uid] = name
            return name
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) { reload() }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let id = tableColumn?.identifier, let column = Column(rawValue: id.rawValue), row < rows.count else { return nil }
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? Cell ?? Cell(id: id, hasIcon: column == .name, isNumeric: column.isNumeric)
            configure(cell, column, rows[row])
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isReloading, let table else { return }
            parent.selection = table.selectedRow >= 0 && table.selectedRow < rows.count ? rows[table.selectedRow].key : nil
        }

        private func configure(_ cell: Cell, _ column: Column, _ p: ProcessReading) {
            let text: String
            switch column {
            case .name:
                text = p.name
                cell.imageView?.image = IconCache.shared.icon(for: p)
            case .pid: text = String(p.pid)
            case .cpu: text = p.cpu.map { Format.number($0, digits: 1) } ?? "–"
            case .memory: text = p.memory.map { Format.bytes($0) } ?? "–"
            case .threads: text = p.threads.map(String.init) ?? "–"
            case .power: text = p.watts.map { $0 < 0.0005 ? "0" : Format.watts($0) } ?? "–"
            case .state: text = p.state.title
            case .age: text = Format.duration(Date().timeIntervalSince(p.startDate))
            case .user: text = user(p.uid)
            }
            if cell.textField?.stringValue != text { cell.textField?.stringValue = text }
            let isQuiet = text == "–" || (column == .cpu && (p.cpu ?? 0) < 0.1) || column == .user || column == .state
            cell.textField?.textColor = isQuiet ? .secondaryLabelColor : .labelColor
        }
    }

    final class Cell: NSTableCellView {
        init(id: NSUserInterfaceItemIdentifier, hasIcon: Bool, isNumeric: Bool) {
            super.init(frame: .zero)
            identifier = id
            let label = NSTextField(labelWithString: "")
            label.font = isNumeric ? .monospacedDigitSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12)
            label.alignment = isNumeric ? .right : .left
            label.lineBreakMode = .byTruncatingMiddle
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            textField = label
            var leading = leadingAnchor
            if hasIcon {
                let icon = NSImageView()
                icon.translatesAutoresizingMaskIntoConstraints = false
                addSubview(icon)
                imageView = icon
                NSLayoutConstraint.activate([icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                                             icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16)])
                leading = icon.trailingAnchor
            }
            NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: leading, constant: hasIcon ? 7 : 2), label.centerYAnchor.constraint(equalTo: centerYAnchor),
                                         label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)])
        }

        required init?(coder: NSCoder) { nil }
    }
}
