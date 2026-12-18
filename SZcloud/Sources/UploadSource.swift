import Foundation

/// 上传源（安卓 UploadSource.java 的移植）：
/// 本地 File 或外部 URL；polyglot 模式前缀一段 2.8KB 真视频 MP4 并把名字改成 .mp4（过 dlna 内容嗅探）。
final class UploadSource {
    /// 2.8KB 合法 H.264 MP4（64x64 1s，moov 前置）—— dlna 闸门认「真视频」
    static let POLY_HEAD: [UInt8] = {
        guard let data = Data(base64Encoded: POLY_HEAD_B64) else { return [] }
        return [UInt8](data)
    }()

    private static let POLY_HEAD_B64 = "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"
    var name: String
    var size: Int64
    private let prefix: [UInt8]?
    private let fileURL: URL?

    static func fromFile(_ url: URL, polyglot: Bool) -> UploadSource? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { return nil }
        let len = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return UploadSource(name: finalName(url.lastPathComponent, polyglot),
                            size: len + (polyglot ? Int64(POLY_HEAD.count) : 0),
                            prefix: polyglot ? POLY_HEAD : nil, fileURL: url)
    }

    init(name: String, size: Int64, prefix: [UInt8]?, fileURL: URL?) {
        self.name = name
        self.size = size
        self.prefix = prefix
        self.fileURL = fileURL
    }

    /// polyglot 上传约定：名字以 .mp4 结尾
    static func finalName(_ nm: String, _ polyglot: Bool) -> String {
        if !polyglot { return nm }
        return BaiduApi.isVideoName(nm) ? nm : nm + ".mp4"
    }

    /// 以「前缀 + 文件内容」的拼接视图打开
    func open() throws -> PrefixFileReader {
        guard let url = fileURL else { throw IOException("无法打开 \(name)") }
        return try PrefixFileReader(url: url, prefix: prefix ?? [])
    }

    /// 读 [start, start+len) （start 从拼接流起点计）
    func readSlice(start: Int64, len: Int) throws -> Data {
        let reader = try open()
        defer { reader.close() }
        var skip = start
        while skip > 0 {
            let sk = reader.skip(skip)
            if sk <= 0 {
                if reader.readByte() < 0 { throw IOException("读取分片越过文件尾") }
                skip -= 1
            } else {
                skip -= sk
            }
        }
        var out = Data(capacity: len)
        var got = 0
        var buf = [UInt8](repeating: 0, count: min(65536, max(1, len)))
        while got < len {
            let n = reader.read(&buf, maxLength: min(buf.count, len - got))
            if n <= 0 { throw IOException("读取分片提前结束") }
            out.append(contentsOf: buf[0..<n])
            got += n
        }
        return out
    }
}

/// 「可选前缀 + 文件」的字节流读取器
final class PrefixFileReader {
    private let prefix: [UInt8]
    private let fh: FileHandle
    private var prefixPos = 0
    private var filePos: Int64 = 0
    private var fileLen: Int64 = 0

    init(url: URL, prefix: [UInt8]) throws {
        self.prefix = prefix
        self.fh = try FileHandle(forReadingFrom: url)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        self.fileLen = (attrs[.size] as? NSNumber)?.int64Value ?? 0
    }

    func close() {
        try? fh.close()
    }

    /// 跳过 n 字节，返回实际跳过数
    func skip(_ n: Int64) -> Int64 {
        var remain = n
        var did: Int64 = 0
        // 先跳前缀
        let prefLeft = prefix.count - prefixPos
        if prefLeft > 0 && remain > 0 {
            let take = Int(min(Int64(prefLeft), remain))
            prefixPos += take
            remain -= Int64(take)
            did += Int64(take)
        }
        if remain > 0 {
            let fileLeft = fileLen - filePos
            let take = min(remain, max(0, fileLeft))
            if take > 0 {
                filePos += take
                try? fh.seek(toOffset: UInt64(filePos))
                remain -= take
                did += take
            }
        }
        return did
    }

    /// 读一个字节（EOF 返回 -1）
    func readByte() -> Int {
        var b = [UInt8](repeating: 0, count: 1)
        let n = read(&b, maxLength: 1)
        return n > 0 ? Int(b[0]) : -1
    }

    /// 读最多 maxLength 字节，返回实际数（0=EOF）
    func read(_ buf: inout [UInt8], maxLength: Int) -> Int {
        var want = maxLength
        var got = 0
        let prefLeft = prefix.count - prefixPos
        if prefLeft > 0 && want > 0 {
            let take = min(prefLeft, want)
            for k in 0..<take { buf[got + k] = prefix[prefixPos + k] }
            prefixPos += take
            got += take
            want -= take
        }
        if want > 0 && filePos < fileLen {
            let take = Int(min(Int64(want), fileLen - filePos))
            try? fh.seek(toOffset: UInt64(filePos))
            if let d = try? fh.read(upToCount: take), !d.isEmpty {
                let bytes = [UInt8](d)
                for k in 0..<bytes.count { buf[got + k] = bytes[k] }
                got += bytes.count
                filePos += Int64(bytes.count)
            }
        }
        return got
    }
}
