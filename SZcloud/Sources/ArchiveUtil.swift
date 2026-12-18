import Foundation
import SSZipArchive
import PLzmaSDK

/// 本地解压（安卓 ArchiveUtil.java 的移植）：zip（SSZipArchive，支持 ZipCrypto/AES 密码）+ 7z（PLzmaSDK，支持密码）
enum ArchiveUtil {

    /// 首字节嗅探 zip / 7z（.mp4 实为 zip 也能识别）
    static func sniff(_ f: URL) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: f) else { return nil }
        defer { try? fh.close() }
        guard let data = try? fh.read(upToCount: 6), data.count >= 4 else { return nil }
        let b = [UInt8](data)
        if b[0] == 0x50 && b[1] == 0x4B && (b[2] == 3 || b[2] == 5) && (b[3] == 4 || b[3] == 6) { return "zip" }
        if b.count >= 6 && b[0] == 0x37 && b[1] == 0x7A && b[2] == 0xBC && b[3] == 0xAF && b[4] == 0x27 && b[5] == 0x1C { return "7z" }
        return nil
    }

    static func extKind(_ name: String) -> String? {
        let n = name.lowercased()
        if n.hasSuffix(".zip") { return "zip" }
        if n.hasSuffix(".7z") { return "7z" }
        return nil
    }

    struct PolyHit { let offset: Int64; let kind: String }

    /// polyglot 检测：媒体头（JPEG FF D8 FF 或 MP4 ftyp）+ 后随 zip/7z/rar 魔数
    static func polyglotPrefix(_ f: URL) -> PolyHit? {
        guard let fh = try? FileHandle(forReadingFrom: f) else { return nil }
        defer { try? fh.close() }
        let total = ((try? FileManager.default.attributesOfItem(atPath: f.path)[.size]) as? NSNumber)?.int64Value ?? 0
        guard let headData = try? fh.read(upToCount: 12), headData.count >= 12 else { return nil }
        let h = [UInt8](headData)
        let jpeg = h[0] == 0xFF && h[1] == 0xD8 && h[2] == 0xFF
        let mp4 = h[4] == 0x66 && h[5] == 0x74 && h[6] == 0x79 && h[7] == 0x70 // "ftyp"
        if !jpeg && !mp4 { return nil }
        let maxLen = Int(min(total, 1 << 20))
        guard maxLen >= 9 else { return nil }
        try? fh.seek(toOffset: 0)
        guard let bufData = try? fh.read(upToCount: maxLen) else { return nil }
        let buf = [UInt8](bufData)
        var i = 3
        while i + 6 <= buf.count {
            if buf[i] == 0x50 && buf[i + 1] == 0x4B && (buf[i + 2] == 3 || buf[i + 2] == 5) && (buf[i + 3] == 4 || buf[i + 3] == 6) {
                return PolyHit(offset: Int64(i), kind: "zip")
            }
            if buf[i] == 0x37 && buf[i + 1] == 0x7A && buf[i + 2] == 0xBC && buf[i + 3] == 0xAF && buf[i + 4] == 0x27 && buf[i + 5] == 0x1C {
                return PolyHit(offset: Int64(i), kind: "7z")
            }
            if buf[i] == 0x52 && buf[i + 1] == 0x61 && buf[i + 2] == 0x72 && buf[i + 3] == 0x21 && buf[i + 4] == 0x1A && buf[i + 5] == 0x07 {
                return PolyHit(offset: Int64(i), kind: "rar")
            }
            i += 1
        }
        return nil
    }

    /// 去掉前 off 字节，其余另存为 dst
    static func stripPrefix(_ src: URL, off: Int64, to dst: URL) throws {
        let inFh = try FileHandle(forReadingFrom: src)
        defer { try? inFh.close() }
        FileManager.default.createFile(atPath: dst.path, contents: nil)
        let outFh = try FileHandle(forWritingTo: dst)
        defer { try? outFh.close() }
        try inFh.seek(toOffset: UInt64(off))
        while true {
            guard let d = try inFh.read(upToCount: 65536), !d.isEmpty else { break }
            try outFh.write(contentsOf: d)
        }
    }

    final class ZipProgress: NSObject, SSZipArchiveDelegate {
        let cb: (Int64, Int64) -> Void
        let cancelCheck: () -> Bool
        init(cb: @escaping (Int64, Int64) -> Void, cancelCheck: @escaping () -> Bool = { false }) {
            self.cb = cb
            self.cancelCheck = cancelCheck
        }
        func zipArchiveProgressEvent(_ loaded: UInt64, total: UInt64) {
            cb(Int64(loaded), Int64(total))
        }
        /// 取消：从这一刻起每个条目解压前返回 false → 快速跳过余下所有文件（等效中止）
        func zipArchiveShouldUnzipFile(at fileIndex: Int, totalFiles: Int, archivePath: String, fileInfo: unz_file_info) -> Bool {
            return !cancelCheck()
        }
    }

    /// 解压到 outDir。返回解出的文件数；密码错误/格式不支持/已取消抛 IOException
    static func extract(_ archive: URL, _ outDir: URL, _ password: String?,
                        progress: ((Int, Int, String, Int64, Int64) -> Void)? = nil,
                        cancel: (() -> Bool)? = nil) throws -> Int {
        var kind = extKind(archive.lastPathComponent)
        if kind == nil { kind = sniff(archive) }
        guard let kind = kind else { throw IOException("不支持的压缩格式（仅 zip / 7z）") }
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        if kind == "zip" { return try extractZip(archive, outDir, password, progress, cancel) }
        return try extract7z(archive, outDir, password, progress, cancel)
    }

    private static func extractZip(_ archive: URL, _ outDir: URL, _ password: String?,
                                   _ progress: ((Int, Int, String, Int64, Int64) -> Void)?,
                                   _ cancel: (() -> Bool)?) throws -> Int {
        var err: NSError? = nil
        let dlg = ZipProgress(cb: { loaded, total in
            progress?(0, -1, "", loaded, total)
        }, cancelCheck: { cancel?() ?? false })
        let pw: String? = (password?.isEmpty ?? true) ? nil : password
        let ok = SSZipArchive.unzipFile(atPath: archive.path, toDestination: outDir.path,
                                        preserveAttributes: true, overwrite: true,
                                        password: pw, error: &err, delegate: dlg)
        if cancel?() == true { throw IOException("已取消") }
        if !ok {
            let m = err?.localizedDescription ?? "解压失败"
            throw IOException(m)
        }
        return 0
    }

    private static func extract7z(_ archive: URL, _ outDir: URL, _ password: String?,
                                  _ progress: ((Int, Int, String, Int64, Int64) -> Void)?,
                                  _ cancel: (() -> Bool)?) throws -> Int {
        do {
            let inStream = try InStream(path: try Path(archive.path))
            let decoder = try Decoder(stream: inStream, fileType: FileType.sevenZ, delegate: nil)
            if let pw = password, !pw.isEmpty { try decoder.setPassword(pw) }
            let opened = try decoder.open()
            if !opened { throw IOException("7z 打开失败") }
            // 取消：轮询 cancel → decoder.abort()（线程安全，可中止 extract）
            var finished = false
            if let ck = cancel {
                let th = Thread {
                    while !finished {
                        if ck() { try? decoder.abort(); break }
                        Thread.sleep(forTimeInterval: 0.3)
                    }
                }
                th.start()
            }
            let done: Bool
            do {
                done = try decoder.extract(to: try Path(outDir.path))
            } catch {
                finished = true
                if cancel?() == true { throw IOException("已取消") }
                throw error
            }
            finished = true
            if cancel?() == true { throw IOException("已取消") }
            if !done { throw IOException("7z 解压失败") }
            return 0
        } catch let e as IOException {
            throw e
        } catch {
            throw IOException("7z 解压失败：\(error.localizedDescription)")
        }
    }

    /// 列目录（一层，按名排序）
    static func listFiles(_ dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: []))?.sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
    }

    /// 递归计数 outDir 下的文件数
    static func countFiles(_ dir: URL) -> Int {
        var n = 0
        if let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) {
            for case let f as URL in en {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: f.path, isDirectory: &isDir), !isDir.boolValue { n += 1 }
            }
        }
        return n
    }
}
