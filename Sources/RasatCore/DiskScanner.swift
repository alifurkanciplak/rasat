import CProbe
import Foundation

public enum FileCategory: Int, CaseIterable, Sendable, Codable, Identifiable {
    case video, image, audio, document, archive, code, app, diskImage, database, other
    public var id: Int { rawValue }

    public var title: String {
        ["Video", "Görsel", "Ses", "Belge", "Arşiv", "Kod ve metin", "Uygulama ve kitaplık", "Sanal disk ve imaj",
         "Veritabanı ve model", "Diğer"][rawValue]
    }

    private static let table: [String: FileCategory] = {
        let groups: [(FileCategory, String)] = [
            (.video, "mp4 mov mkv avi m4v webm mts wmv flv mpg mpeg braw prproj fcpbundle"),
            (.image, "jpg jpeg png heic heif gif tif tiff raw cr2 cr3 nef arw dng psd webp bmp svg ai icns avif jxl"),
            (.audio, "mp3 wav aac flac m4a aif aiff ogg opus caf mid logicx"),
            (.document, "pdf doc docx xls xlsx ppt pptx pages numbers key epub txt rtf md csv odt mobi"),
            (.archive, "zip gz tgz tar bz2 xz 7z rar zst lz4 br jar whl deb rpm pkg xip ipa apk"),
            (.code, "swift c h m mm cpp hpp rs go py js jsx ts tsx java kt rb php html css scss json xml yml yaml toml sh sql ipynb map lock plist strings"),
            (.app, "dylib so a o exe dll framework bundle node pyc class wasm car metallib nib bin rlib rmeta swiftmodule pcm"),
            (.diskImage, "dmg iso img vmdk vdi qcow2 vhd vhdx sparseimage sparsebundle utm hdd ova ipsw band simruntime"),
            (.database, "db sqlite sqlite3 sqlite-wal realm mdb ldb gguf safetensors pt pth onnx mlmodelc weights parquet npy pack idx"),
        ]
        var map: [String: FileCategory] = [:]
        for (category, list) in groups { for ext in list.split(separator: " ") { map[String(ext)] = category } }
        return map
    }()

    public static func of(name: String) -> FileCategory {
        let lower = name.lowercased()
        if lower == "docker.raw" { return .diskImage }
        guard let dot = lower.lastIndex(of: "."), dot != lower.startIndex else { return .other }
        return table[String(lower[lower.index(after: dot)...])] ?? .other
    }
}

public struct ScannedFile: Sendable, Identifiable {
    public var id: Int
    public var folder: Int
    public var name: String
    public var allocated: Int64
    public var logical: Int64
    /// Bytes that would come back if only this file were deleted; nil if APFS did not report it.
    public var reclaimable: Int64?
    public var isSparse: Bool
    public var isCompressed: Bool
    public var linkCount: Int
    public var category: FileCategory { .of(name: name) }
}

public struct ScanProgress: Sendable {
    public init() {}
    public var files = 0
    public var folders = 0
    public var bytes: Int64 = 0
    public var path = ""
    /// 0...1 when the target is a whole volume, otherwise nil.
    public var fraction: Double?
}

public struct ScanResult: Sendable {
    public struct Folder: Sendable {
        public var name: String
        public var parent: Int
        public var allocated: Int64 = 0
        public var logical: Int64 = 0
        public var files = 0
        var smallFiles: Int64 = 0
    }

    public struct TypeTotal: Sendable, Identifiable {
        public var category: FileCategory
        public var allocated: Int64
        public var count: Int
        public var id: Int { category.rawValue }
    }

    /// One tile or row: a folder, a large file, or the sum of the small files in a folder.
    public struct Item: Sendable, Identifiable {
        public enum Kind: Sendable, Hashable { case folder(Int), file(Int), smallFiles(Int) }
        public var kind: Kind
        public var name: String
        public var allocated: Int64
        public var category: FileCategory?
        public var id: Kind { kind }
    }

    public var root: String
    public var folders: [Folder]
    /// Files of at least `DiskScanner.fileThreshold`, largest first.
    public var files: [ScannedFile]
    public var types: [TypeTotal]
    public var apps: [Int]
    public var fileCount: Int
    public var symlinks: Int
    /// Extra hard-link names that were found but not counted again.
    public var hardLinkDuplicates: Int
    /// Bytes that look used in several clones but exist once on disk.
    public var cloneSavings: Int64
    public var cloudOnlyFiles: Int
    public var cloudOnlyBytes: Int64
    public var skippedMounts: Int
    public var denied: [String]
    public var duration: Double
    public var finishedAt: Date
    private var childFolders: [[Int32]]
    private var filesByFolder: [Int32: [Int32]]

    public var allocated: Int64 { folders[0].allocated }
    public var logical: Int64 { folders[0].logical }

    init(root: String, folders: [Folder], files: [ScannedFile], state: DiskScanner.Shared, duration: Double) {
        self.root = root
        self.duration = duration
        finishedAt = Date()
        fileCount = state.progress.files
        symlinks = state.symlinks
        hardLinkDuplicates = state.hardLinkDuplicates
        cloneSavings = state.cloneSavings
        cloudOnlyFiles = state.cloudOnlyFiles
        cloudOnlyBytes = state.cloudOnlyBytes
        skippedMounts = state.skippedMounts
        denied = state.denied
        types = state.types.enumerated().compactMap { i, t in
            t.1 > 0 ? TypeTotal(category: FileCategory(rawValue: i)!, allocated: t.0, count: t.1) : nil
        }.sorted { $0.allocated > $1.allocated }

        // Children always come after their parent, so one backward pass sums the whole tree.
        var folders = folders
        childFolders = Array(repeating: [], count: folders.count)
        for i in stride(from: folders.count - 1, to: 0, by: -1) {
            let p = folders[i].parent
            folders[p].allocated += folders[i].allocated
            folders[p].logical += folders[i].logical
            folders[p].files += folders[i].files
            childFolders[p].append(Int32(i))
        }
        self.folders = folders
        self.files = files.sorted { $0.allocated > $1.allocated }.enumerated().map { i, f in var f = f; f.id = i; return f }
        filesByFolder = [:]
        for f in self.files { filesByFolder[Int32(f.folder), default: []].append(Int32(f.id)) }

        apps = folders.indices.filter { i in
            guard folders[i].name.hasSuffix(".app") else { return false }
            var p = folders[i].parent
            while p > 0 { if folders[p].name.hasSuffix(".app") { return false }; p = folders[p].parent }
            return true
        }.sorted { folders[$0].allocated > folders[$1].allocated }
    }

    public func path(of folder: Int) -> String {
        var parts: [String] = []
        var i = folder
        while i > 0 { parts.append(folders[i].name); i = folders[i].parent }
        let base = root == "/" ? "" : root
        return parts.isEmpty ? root : base + "/" + parts.reversed().joined(separator: "/")
    }

    public func path(of file: ScannedFile) -> String {
        let folder = path(of: file.folder)
        return folder == "/" ? "/" + file.name : folder + "/" + file.name
    }

    public func ancestors(of folder: Int) -> [Int] {
        var out = [folder], i = folder
        while i > 0 { i = folders[i].parent; out.append(i) }
        return out.reversed()
    }

    public func items(in folder: Int) -> [Item] {
        var out = childFolders[folder].map { Item(kind: .folder(Int($0)), name: folders[Int($0)].name, allocated: folders[Int($0)].allocated) }
        out += (filesByFolder[Int32(folder)] ?? []).map {
            let f = files[Int($0)]
            return Item(kind: .file(f.id), name: f.name, allocated: f.allocated, category: f.category)
        }
        if folders[folder].smallFiles > 0 {
            out.append(Item(kind: .smallFiles(folder), name: "Küçük dosyalar", allocated: folders[folder].smallFiles))
        }
        return out.filter { $0.allocated > 0 }.sorted { $0.allocated > $1.allocated }
    }

    /// Sparse files and disk images: the ones whose Finder size differs from what they occupy.
    public var specialFiles: [ScannedFile] {
        files.filter { $0.category == .diskImage || $0.isSparse }.sorted { $0.logical > $1.logical }
    }
}

/// Parallel, cancellable, read-only directory walk. Never follows symbolic links, never crosses mount points and
/// never triggers downloads of cloud-only files.
public enum DiskScanner {
    public static let fileThreshold: Int64 = 4_000_000

    public enum Update: Sendable { case progress(ScanProgress), finished(ScanResult), failed(String) }

    private static let dataless: UInt32 = 0x4000_0000 // SF_DATALESS
    private static let compressed: UInt32 = 0x20      // UF_COMPRESSED

    final class Shared: @unchecked Sendable {
        let condition = NSCondition()
        var queue: [Int] = []
        var busy = 0
        var isCancelled = false
        var folders: [ScanResult.Folder] = []
        var files: [ScannedFile] = []
        var types = [(Int64, Int)](repeating: (0, 0), count: FileCategory.allCases.count)
        var seenLinks: Set<UInt64> = []
        var seenClones: Set<UInt64> = []
        var progress = ScanProgress()
        var symlinks = 0, hardLinkDuplicates = 0, cloudOnlyFiles = 0, skippedMounts = 0
        var cloneSavings: Int64 = 0, cloudOnlyBytes: Int64 = 0
        var denied: [String] = []
        let root: String

        init(root: String) {
            self.root = root
            folders = [ScanResult.Folder(name: (root as NSString).lastPathComponent, parent: 0)]
            queue = [0]
        }

        func path(of index: Int) -> String {
            var parts: [String] = []
            var i = index
            while i > 0 { parts.append(folders[i].name); i = folders[i].parent }
            return parts.isEmpty ? root : (root == "/" ? "" : root) + "/" + parts.reversed().joined(separator: "/")
        }
    }

    private struct Entry { var name: String; var raw: rs_entry }
    private final class Batch { var entries: [Entry] = [] }

    public static func scan(_ root: String, expectedBytes: Double? = nil, workers: Int = 4) -> AsyncStream<Update> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let shared = Shared(root: root)
            let started = awakeSeconds()
            continuation.onTermination = { _ in
                shared.condition.withLock { shared.isCancelled = true; shared.condition.broadcast() }
            }
            let group = DispatchGroup()
            for _ in 0..<workers {
                group.enter()
                let thread = Thread { work(shared); group.leave() }
                thread.qualityOfService = .utility
                thread.stackSize = 1 << 20
                thread.start()
            }
            let ticker = Task.detached(priority: .utility) {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                    let p = shared.condition.withLock { shared.progress }
                    var q = p
                    if let expectedBytes, expectedBytes > 0 { q.fraction = min(0.99, Double(p.bytes) / expectedBytes) }
                    continuation.yield(.progress(q))
                }
            }
            group.notify(queue: .global(qos: .utility)) {
                ticker.cancel()
                if !shared.isCancelled {
                    if shared.folders.count == 1, shared.progress.files == 0, !shared.denied.isEmpty {
                        continuation.yield(.failed("Bu konum okunamadı. macOS erişim izni vermemiş olabilir."))
                    } else {
                        continuation.yield(.finished(ScanResult(root: root, folders: shared.folders, files: shared.files,
                                                                state: shared, duration: awakeSeconds() - started)))
                    }
                }
                continuation.finish()
            }
        }
    }

    private static func work(_ s: Shared) {
        rs_disable_materialization()
        let capacity = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        defer { buffer.deallocate() }
        let batch = Batch()
        while true {
            s.condition.lock()
            while s.queue.isEmpty, s.busy > 0, !s.isCancelled { s.condition.wait() }
            guard !s.isCancelled, let folder = s.queue.popLast() else {
                s.condition.broadcast()
                s.condition.unlock()
                return
            }
            s.busy += 1
            let path = s.path(of: folder)
            s.progress.path = path
            s.condition.unlock()

            batch.entries.removeAll(keepingCapacity: true)
            let error = rs_dir_scan(path, buffer, capacity, Unmanaged.passUnretained(batch).toOpaque()) { context, entry in
                let e = entry.pointee
                Unmanaged<Batch>.fromOpaque(context!).takeUnretainedValue().entries.append(Entry(name: String(cString: e.name), raw: e))
            }

            s.condition.lock()
            if error != 0 { s.denied.append(path) }
            for entry in batch.entries { add(entry, to: folder, s) }
            s.progress.folders += 1
            s.busy -= 1
            s.condition.broadcast()
            s.condition.unlock()
        }
    }

    /// Accounting rules. Called with the lock held.
    private static func add(_ entry: Entry, to folder: Int, _ s: Shared) {
        let e = entry.raw
        switch Int(e.type) {
        case RS_ENTRY_DIR:
            if e.mount_point { s.skippedMounts += 1; return }
            s.folders.append(ScanResult.Folder(name: entry.name, parent: folder))
            s.queue.append(s.folders.count - 1)
        case RS_ENTRY_LINK:
            s.symlinks += 1
        case RS_ENTRY_FILE:
            s.progress.files += 1
            if e.bsd_flags & dataless != 0 {
                s.cloudOnlyFiles += 1
                s.cloudOnlyBytes += e.logical
                return
            }
            // A hard link is another name for the same inode: count it once.
            if e.link_count > 1, !s.seenLinks.insert(e.file_id).inserted {
                s.hardLinkDuplicates += 1
                return
            }
            // Clones share blocks: the first one carries the shared bytes, later ones only their private bytes.
            var charged = e.allocated
            if e.ext_flags & 1 != 0, e.clone_id != 0, e.private_size >= 0, !s.seenClones.insert(e.clone_id).inserted {
                charged = min(e.allocated, e.private_size)
                s.cloneSavings += e.allocated - charged
            }
            s.folders[folder].allocated += charged
            s.folders[folder].logical += e.logical
            s.folders[folder].files += 1
            s.progress.bytes += charged
            let category = FileCategory.of(name: entry.name).rawValue
            s.types[category].0 += charged
            s.types[category].1 += 1
            let isCompressed = e.bsd_flags & compressed != 0
            let isSparse = !isCompressed && e.logical > 50_000_000 && Double(e.allocated) < Double(e.logical) * 0.9
            if charged >= fileThreshold || isSparse {
                s.files.append(ScannedFile(id: 0, folder: folder, name: entry.name, allocated: charged, logical: e.logical,
                                           reclaimable: e.private_size >= 0 ? e.private_size : nil, isSparse: isSparse,
                                           isCompressed: isCompressed, linkCount: Int(e.link_count)))
            } else {
                s.folders[folder].smallFiles += charged
            }
        default: break
        }
    }
}
