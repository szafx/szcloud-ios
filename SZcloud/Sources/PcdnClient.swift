import Foundation
import CryptoKit
import CommonCrypto

/// 「PCDN通道」：复刻官方客户端「优化速率」的 bcsp2p 边缘节点多源直拉（安卓 PcdnClient.java 的 1:1 移植）。
/// 链路：cms/fgid → query_peer（/seed 调度，AES-128-ECB 帧，key=MD5(ts||cmd)）
///      → POST /pop/tpdata 512KB 块（Content-Crc 校验）→ locatedownload(eck=1) 取内容密钥
///      → AES-256-CTR 逐 8KB slice 解密（key_i=SHA256(keyHex+i)，ctr_i=SHA256(ivHex+i)[:16]）。
/// 实测 ~2-3MB/s（免券）。服务端不校验 token/uk（常量即可），与账号/本机共享带宽无关。
/// 全部字段/算法来自 2026-12-19 PoC（_会话\2026-12-19_pcdn_poc\pcdn_client.py，字节级验证过）。
enum PcdnClient {
    static let BLOCK: Int64 = 1048576   // 1MiB 请求块（YunX 同款：抓包与内核均用 1MiB）
    static let SEED_HOST = "nj.t.bcsp2p.baidu.com"
    static let P2SP_UA = "netdisk;P2SP;3.0.20.234;netdisk;8.11.7.101;PC;PC-Windows;10.0.26200;WindowsBaiduYunGuanJia"
    static let TPDATA_TOKEN = "BDIMXV2-O_FBE4CB0D8A794195B7ACC81F48A4961D-C_0-D_E823_8FA6_BF53_0001_001B_444A_456D_1180.-M_BCFCE7067486-V_C24244B9"
    static let SDK_VERSION = "3.0.20.234"
    static let PEERID: [UInt8] = hex("d8012fd519135d3fae658c0c5070a726")
    static let IPV6_PUBLIC: [UInt8] = hex("24098a282edc04c4ad63efae93939abd")
    static let IPV6_PORT: UInt64 = 8793
    static let INTERNAL_IP: UInt64 = 0x6F00A8C0
    static let TP_F16: UInt64 = 3989418688
    static let TP_F17: UInt64 = 3948775256

    /// 并行 worker 数（安卓 1.2.6 同款：手机实测 8 连接 6.7~16MB/s vs 4 连接 3.5~4.1）
    static let PARALLEL = 8

    /// 单连接慢节点阈值：1MiB 块 <128KiB/s → 冷却 60s 换节点（8 worker 分一条 peer 时单连接本就 200-400KB/s，别定太高）
    static let SLOW_BPS = 128.0 * 1024.0
    /// 候选排序默认速度分（未知 peer = 中位）
    static let SCORE_DEFAULT = 400_000.0

    // MARK: - 深度调度小模型（在线统计代价模型，安卓 SchedModel 的 1:1 移植）

    /// 块级调度代价模型：回答「这一块走 PCDN 还是直接 CDN 补齐」。纯在线统计，无外部依赖。
    /// - estPcdn(chunk): 该 chunk 的 PCDN 单块速度（EWMA，收缩到全局先验）
    /// - estCdn(): CDN 补齐实测速度（EWMA；未知时用 csl 档位先验：0→5MB/s、100x→1MB/s、80→90KB/s）
    /// - preferCdn: estPcdn < estCdn × 0.25（PCDN 预期比 CDN 慢 4 倍以上才跳过 PCDN）
    /// - 每 32 块强制探测一次 PCDN（保持估计新鲜，防「一直 CDN 导致 PCDN 没样本」的反馈环）
    final class SchedModel {
        var gPcdn = 1.5e6            // 全局 PCDN 单块单连接速度 EWMA（先验 1.5MB/s，乐观→新文件先走 PCDN）
        var cSpd = [Double](repeating: 0, count: 8)
        var cCnt = [Int](repeating: 0, count: 8)
        var cdn = 0.0                // CDN 补齐实测速度 EWMA（0=未测）
        var cdnPrior = 0.0           // csl 档位先验
        var cdnCsl = ""
        var cdnLink = ""             // 缓存直链（避免每块 resolve）

        func estPcdn(_ ch: Int) -> Double {
            guard ch >= 0 && ch < 8 else { return gPcdn }
            return (cSpd[ch] * Double(cCnt[ch]) + gPcdn * 2.0) / (Double(cCnt[ch]) + 2.0)
        }

        func estCdn() -> Double { cdn > 0 ? cdn : cdnPrior }

        // —— 离线训练权重（_会话\train_sched_model.py → sched_model.json「blk」，安卓同款）——
        // log(单连接速度 MB/s) = v·φ, φ=[bias, cov, log1p_cov, chunk, est_pcdn, est_cdn, pos]
        static let ML_MU: [Double] = [1.0, 7.007036, 1.841767, 3.361228, 1.886131, 0.896834, 0.487307]
        static let ML_SD: [Double] = [1.0, 6.002952, 0.679807, 2.301111, 1.863718, 0.899039, 0.292517]
        static let ML_V: [Double] = [0.262140, -0.021918, -0.042556, -0.073028, 0.574060, -0.018662, 0.097873]

        /// 训练模型预测：该块 PCDN 单连接速度（B/s）。特征全为决策时可得量。
        func mlSpeed(_ ch: Int, _ cov: Int, _ pos: Double) -> Double {
            let x: [Double] = [1.0, Double(cov), log1p(Double(max(0, cov))), Double(ch),
                               estPcdn(ch) / 1e6, estCdn() / 1e6, pos]
            var z = 0.0
            for j in 0..<x.count {
                let xn = (j == 0) ? 1.0 : (x[j] - SchedModel.ML_MU[j]) / SchedModel.ML_SD[j]
                z += SchedModel.ML_V[j] * xn
            }
            return exp(z) * 1e6
        }

        func preferCdn(_ ch: Int, _ cov: Int, _ pos: Double) -> Bool {
            let ec = estCdn()
            if ec <= 0 { return false }
            return mlSpeed(ch, cov, pos) < ec * 0.25
        }

        func notePcdn(_ ch: Int, _ bps: Double) {
            gPcdn = gPcdn * 0.8 + bps * 0.2
            if ch >= 0 && ch < 8 {
                cSpd[ch] = cCnt[ch] == 0 ? bps : cSpd[ch] * 0.6 + bps * 0.4
                if cCnt[ch] < 8 { cCnt[ch] += 1 }
            }
        }

        func noteCdn(_ bps: Double) { cdn = cdn <= 0 ? bps : cdn * 0.6 + bps * 0.4 }

        func noteCsl(_ csl: String) {
            if csl.isEmpty { return }
            cdnCsl = csl
            // 先验按 1.2.12 遥测实测（8 并发下每请求）：csl=0 p50≈1.3-1.5MB/s；1001 gap≈0.2-0.5MB/s（1.2.13 修正）
            if csl == "0" { cdnPrior = 1.5e6 }
            else if csl.hasPrefix("100") { cdnPrior = 0.6e6 }
            else if csl == "80" { cdnPrior = 90e3 }
            else { cdnPrior = 0.6e6 }
        }
    }

    /// 块 → 8 等分 chunk（与 peer ranges 的 8 等分对齐：chunk = ceil(units/8) 个 2MiB unit）
    static func chunkOf(_ blockIdx: Int64, _ total: Int64) -> Int {
        let units = max(Int64(1), (total + (2 << 20) - 1) / (2 << 20))
        let cu = max(Int64(1), (units + 7) / 8)
        let u = blockIdx * BLOCK / (2 << 20)
        return Int(min(Int64(7), u / cu))
    }

    static func coverCount(_ peers: [PcdnPeer], _ b: Int64) -> Int {
        var n = 0
        for p in peers where p.covers(b) { n += 1 }
        return n
    }

    static func csvSafe(_ s: String) -> String {
        s.replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
    }

    private static let blockLogLock = NSLock()

    /// 块级遥测：一行一条 CSV（Documents/Download/pcdn_blocks.log → 离线分析/调模型）
    static func blockLog(_ line: String) {
        blockLogLock.lock()
        defer { blockLogLock.unlock() }
        let fm = FileManager.default
        let dir = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Download")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("pcdn_blocks.log")
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let sz = attrs[.size] as? NSNumber, sz.intValue > 500_000 {
            try? fm.removeItem(at: url)
        }
        let data = Data((line + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
            try? h.close()
        } else {
            try? data.write(to: url)
        }
    }

    /// 在途 URLSession task 表（pause/cancel 时全量 cancel，毫秒级打断阻塞等待）
    private static let activeLock = NSLock()
    private static var activeTasks: [(task: URLSessionDataTask, owner: BFTask?)] = []

    static func cancelAll(_ owner: BFTask? = nil) {
        activeLock.lock()
        var ts: [URLSessionDataTask] = []
        if let o = owner {
            ts = activeTasks.filter { $0.owner === o }.map { $0.task }
            activeTasks.removeAll { $0.owner === o }
        } else {
            ts = activeTasks.map { $0.task }
            activeTasks.removeAll()
        }
        activeLock.unlock()
        for x in ts { x.cancel() }
    }

    // MARK: - 基础工具

    static func hex(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        var i = s.startIndex
        while i < s.endIndex, let j = s.index(i, offsetBy: 2, limitedBy: s.endIndex) {
            out.append(UInt8(s[i..<j], radix: 16) ?? 0)
            i = j
        }
        return out
    }

    static func hexStr(_ b: [UInt8]) -> String {
        b.map { String(format: "%02x", $0) }.joined()
    }

    private static let crcTable: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
            t[i] = c
        }
        return t
    }()

    static func crc32(_ b: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for x in b { c = crcTable[Int((c ^ UInt32(x)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }

    static func crc32(_ d: Data) -> UInt32 { crc32([UInt8](d)) }

    static func md5(_ b: [UInt8]) -> [UInt8] { Array(Insecure.MD5.hash(data: Data(b))) }
    static func sha256(_ s: String) -> [UInt8] { Array(SHA256.hash(data: Data(s.utf8))) }

    private static func be32(_ a: inout [UInt8], _ off: Int, _ v: UInt32) {
        a[off] = UInt8((v >> 24) & 0xff); a[off + 1] = UInt8((v >> 16) & 0xff)
        a[off + 2] = UInt8((v >> 8) & 0xff); a[off + 3] = UInt8(v & 0xff)
    }

    private static func le32(_ a: inout [UInt8], _ off: Int, _ v: UInt32) {
        a[off] = UInt8(v & 0xff); a[off + 1] = UInt8((v >> 8) & 0xff)
        a[off + 2] = UInt8((v >> 16) & 0xff); a[off + 3] = UInt8((v >> 24) & 0xff)
    }

    // MARK: - AES（CommonCrypto）

    /// AES-128-ECB（seed 帧；16 字节对齐，调用方自己 pad/unpad）
    static func aesEcb(_ data: [UInt8], key: [UInt8], encrypt: Bool) -> [UInt8]? {
        let n = data.count
        let kn = key.count
        guard n % 16 == 0, n > 0 else { return nil }
        var out = [UInt8](repeating: 0, count: n)
        var moved = 0
        let st: CCCryptorStatus = key.withUnsafeBytes { kp in
            data.withUnsafeBytes { ip in
                out.withUnsafeMutableBytes { op in
                    CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode),
                            kp.baseAddress, kn, nil,
                            ip.baseAddress, n,
                            op.baseAddress, n, &moved)
                }
            }
        }
        guard st == CCCryptorStatus(kCCSuccess), moved == n else { return nil }
        return out
    }

    /// AES-256-CTR：16B counter 大端自增；skip = 先丢弃的 keystream 字节数（清 slice 内偏移）
    static func aesCtr(key: [UInt8], ctr: [UInt8], data: [UInt8], skip: Int) -> [UInt8]? {
        let n = data.count
        let kn = key.count
        var ref: CCCryptorRef?
        let st: CCCryptorStatus = ctr.withUnsafeBytes { ivp in
            key.withUnsafeBytes { kp in
                CCCryptorCreateWithMode(CCOperation(kCCDecrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                                        CCPadding(ccNoPadding), ivp.baseAddress, kp.baseAddress, kn,
                                        nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &ref)
            }
        }
        guard st == CCCryptorStatus(kCCSuccess), let cryptor = ref else { return nil }
        defer { CCCryptorRelease(cryptor) }
        if skip > 0 {
            let zeros = [UInt8](repeating: 0, count: skip)
            var junk = [UInt8](repeating: 0, count: skip)
            var moved = 0
            _ = zeros.withUnsafeBytes { ip in
                junk.withUnsafeMutableBytes { op in
                    CCCryptorUpdate(cryptor, ip.baseAddress, skip, op.baseAddress, skip, &moved)
                }
            }
        }
        var out = [UInt8](repeating: 0, count: n)
        var moved = 0
        let st2: CCCryptorStatus = data.withUnsafeBytes { ip in
            out.withUnsafeMutableBytes { op in
                CCCryptorUpdate(cryptor, ip.baseAddress, n, op.baseAddress, n, &moved)
            }
        }
        guard st2 == CCCryptorStatus(kCCSuccess), moved == n else { return nil }
        return out
    }

    // MARK: - seed 帧（/seed 调度）

    static func seedEncode(_ payload: [UInt8], ts: UInt32, seq: UInt32, cmd: UInt32 = 0x100008) -> [UInt8]? {
        let pad = 16 - (payload.count % 16)
        let pt = payload + [UInt8](repeating: UInt8(pad), count: pad)
        var hdr = [UInt8](repeating: 0, count: 32)
        be32(&hdr, 4, ts)
        be32(&hdr, 8, cmd)
        hdr[0x0c] = 1; hdr[0x0d] = 0x0a; hdr[0x0e] = 0x1e
        be32(&hdr, 0x0f, 0x030014ea)
        le32(&hdr, 0x14, ts)
        le32(&hdr, 0x18, seq)
        be32(&hdr, 0x1c, UInt32(pt.count))
        let key = md5(Array(hdr[4..<12]))
        guard let ct = aesEcb(pt, key: key, encrypt: true) else { return nil }
        var body = hdr + ct
        let crc = crc32(Array(body[4...]))
        be32(&body, 0, crc)
        return body
    }

    static func seedDecode(_ d: [UInt8]) -> [UInt8]? {
        guard d.count > 32 else { return nil }
        let key = md5(Array(d[4..<12]))
        guard let pt = aesEcb(Array(d[32...]), key: key, encrypt: false), !pt.isEmpty else { return nil }
        let pad = Int(pt.last!)
        guard pad >= 1, pad <= 16, pad <= pt.count else { return nil }
        return Array(pt[0..<(pt.count - pad)])
    }

    // MARK: - 极简 protobuf

    struct Pbf { let num: Int; let v: UInt64; let b: [UInt8]? }

    static func pbVarint(_ v: UInt64) -> [UInt8] {
        var out: [UInt8] = []
        var x = v
        while true {
            if (x & ~0x7F) == 0 { out.append(UInt8(x)); return out }
            out.append(UInt8((x & 0x7F) | 0x80))
            x >>= 7
        }
    }

    static func pbVar(_ fn: Int, _ v: UInt64) -> [UInt8] {
        pbVarint(UInt64(fn) << 3) + pbVarint(v)
    }

    static func pbBytes(_ fn: Int, _ b: [UInt8]) -> [UInt8] {
        pbVarint((UInt64(fn) << 3) | 2) + pbVarint(UInt64(b.count)) + b
    }

    static func pbStr(_ fn: Int, _ s: String) -> [UInt8] { pbBytes(fn, Array(s.utf8)) }

    static func pbParse(_ bytes: [UInt8]) throws -> [Pbf] {
        var out: [Pbf] = []
        var i = 0
        func rdVar() throws -> UInt64 {
            var r: UInt64 = 0
            var s: UInt64 = 0
            while true {
                guard i < bytes.count else { throw IOException("pb varint 截断") }
                let x = bytes[i]; i += 1
                r |= UInt64(x & 0x7F) << s
                if (x & 0x80) == 0 { return r }
                s += 7
                if s > 63 { throw IOException("pb varint 过长") }
            }
        }
        while i < bytes.count {
            let tag = try rdVar()
            let fn = Int(tag >> 3)
            let wt = Int(tag & 7)
            switch wt {
            case 0:
                out.append(Pbf(num: fn, v: try rdVar(), b: nil))
            case 2:
                let ln = Int(try rdVar())
                guard i + ln <= bytes.count else { throw IOException("pb length 越界") }
                out.append(Pbf(num: fn, v: 0, b: Array(bytes[i..<(i + ln)])))
                i += ln
            case 5:
                guard i + 4 <= bytes.count else { throw IOException("pb fixed32 越界") }
                out.append(Pbf(num: fn, v: 0, b: Array(bytes[i..<(i + 4)])))
                i += 4
            case 1:
                guard i + 8 <= bytes.count else { throw IOException("pb fixed64 越界") }
                out.append(Pbf(num: fn, v: 0, b: Array(bytes[i..<(i + 8)])))
                i += 8
            default:
                throw IOException("pb wire \(wt)")
            }
        }
        return out
    }

    // MARK: - fgid / uk

    /// cms/fgid?method=query&path=... → fgid（32hex 小写）+ fsize
    // 1.2.18: fgid/uk 缓存（同一文件重试/同账号多次下载省掉 2 次 900-1600ms apiThrottle + 网络）
    private static var fgidCache: [String: (String, Int64)] = [:]
    private static var ukCacheValue: Int64 = 0
    private static var ukCacheKey = ""

    // 1.2.26: fgid 落盘（JSON: path → {g,s,t}；7 天 TTL）— 跨重启命中省 1 次 apiThrottle+HTTP
    private static let FGID_DISK_TTL: TimeInterval = 7 * 24 * 3600
    private static func fgidFromDisk(_ path: String) -> (String, Int64)? {
        let raw = Prefs.pcdnFgidCache
        guard !raw.isEmpty, let data = raw.data(using: .utf8),
              let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String: Any]],
              let o = all[path] else { return nil }
        let t = (o["t"] as? Double) ?? 0
        if Date().timeIntervalSince1970 - t > FGID_DISK_TTL { return nil }
        guard let g = o["g"] as? String, !g.isEmpty, let sv = o["s"] as? Double, sv > 0 else { return nil }
        return (g, Int64(sv))
    }
    private static func fgidToDisk(_ path: String, _ fg: String, _ fsize: Int64) {
        var all: [String: [String: Any]] = [:]
        if let data = Prefs.pcdnFgidCache.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String: Any]] { all = obj }
        if all.count > 200 { all = [:] }
        all[path] = ["g": fg, "s": Double(fsize), "t": Date().timeIntervalSince1970]
        if let dd = try? JSONSerialization.data(withJSONObject: all), let str = String(data: dd, encoding: .utf8) {
            Prefs.pcdnFgidCache = str
        }
    }

    static func fgid(_ path: String) throws -> (fgid: String, fsize: Int64) {
        if let c = fgidCache[path] { return c }
        if let dc = fgidFromDisk(path) { fgidCache[path] = dc; return dc }   // 1.2.26: 落盘缓存
        let enc = path.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? path
        BaiduApi.apiThrottle()
        let r = try BaiduApi.http("GET", "https://pan.baidu.com/cms/fgid?method=query&path=" + enc, ua: P2SP_UA)
        guard let j = BaiduApi.jdict(r.body) else { throw IOException("fgid 响应异常 (HTTP \(r.code))") }
        let ec = BaiduApi.i(j, "error_code", -1)
        if ec != 0 { throw IOException("fgid err \(ec)") }
        let fg = BaiduApi.s(j, "fgid").lowercased()
        let fsize = BaiduApi.l(j, "fsize", 0)
        guard !fg.isEmpty, fsize > 0 else { throw IOException("fgid 结果不完整") }
        fgidCache[path] = (fg, fsize)
        fgidToDisk(path, fg, fsize)   // 1.2.26: 落盘
        return (fg, fsize)
    }

    /// 账号 uk（query_peer 的 uk/new_uk；服务端其实不校验，填自己的即可）
    static func getUk() throws -> Int64 {
        let key = BaiduApi.md5Hex(BaiduSign.cookieVal(BaiduApi.cookie, "BDUSS"))
        if ukCacheValue > 0 && key == ukCacheKey { return ukCacheValue }
        let pu = Prefs.pcdnUk   // 1.2.26: 落盘缓存（按 BDUSS 指纹校验）
        if pu.hasPrefix(key + ":") {
            if let v = Int64(pu.dropFirst(key.count + 1)), v > 0 { ukCacheValue = v; ukCacheKey = key; return v }
        }
        BaiduApi.apiThrottle()
        let r = try BaiduApi.http("GET", "https://pan.baidu.com/api/gettemplatevariable?fields=%5B%22uk%22%5D", ua: BaiduApi.UA_WEB)
        guard let j = BaiduApi.jdict(r.body), let res = BaiduApi.jdict(j["result"]) else { throw IOException("取 uk 失败") }
        let uk = Int64(BaiduApi.s(res, "uk")) ?? 0
        if uk <= 0 { throw IOException("uk 为空") }
        ukCacheValue = uk
        ukCacheKey = key
        Prefs.pcdnUk = key + ":" + String(uk)   // 1.2.26: 落盘
        return uk
    }

    // MARK: - query_peer（调度）

    static func buildQueryPeer(fgidHex: String, fileSize: Int64, uk: Int64, ts: UInt32, seq: UInt32) -> [UInt8] {
        var ch: [UInt8] = []
        ch += pbVar(1, 2)                                  // protocol_version
        ch += pbVar(2, 0x100008)                           // cmd_type = query_peer
        ch += pbBytes(3, PEERID)                           // peerid 16B
        ch += pbVar(4, UInt64(seq))                        // sequence_number
        ch += pbVar(5, (UInt64(seq) << 32) | UInt64(ts))   // logid = (seq<<32)|ts
        ch += pbStr(7, SDK_VERSION)
        ch += pbVar(8, 1)                                  // user_type
        ch += pbVar(9, UInt64(uk))                         // new_uk
        var p: [UInt8] = []
        p += pbBytes(1, ch)
        p += pbBytes(2, hex(fgidHex))                      // fgid 16B 原始字节
        p += pbVar(3, UInt64(fileSize))
        p += pbVar(4, INTERNAL_IP)
        p += pbVar(5, 0)                                   // resource_capability
        p += pbVar(6, 0)                                   // query_times
        p += pbVar(7, 2)                                   // client_version
        p += pbVar(8, 0)                                   // cursor=0 → 全文件
        p += pbVar(9, 1)                                   // onecloud_flag
        p += pbVar(10, 1)                                  // onecloud_ts_flag
        p += pbVar(11, 3)                                  // ip_type
        p += pbBytes(12, pbBytes(1, IPV6_PUBLIC))          // ipv6_public_ip{ f1 }
        p += pbVar(13, IPV6_PORT)
        p += pbVar(14, 1)                                  // pop_flag
        return p
    }

    struct PcdnPeer {
        var peerid = ""
        var publicIp = ""
        var publicPort = 0
        var tcpPort = 0
        var resourceVersion: Int64 = 0
        var ranges: [(Int, Int)] = []          // [start,end] 单位 2MiB（=4 块）
        var ipType = 0
        var ipv6: String? = nil
        var ipv6Port = 0

        var host: String { ipv6 ?? publicIp }

        func port() -> Int { ipv6 != nil ? (ipv6Port != 0 ? ipv6Port : publicPort) : (publicPort != 0 ? publicPort : tcpPort) }

        func covers(_ blockIdx: Int64) -> Bool {
            let u = Int(blockIdx * BLOCK / (2 * 1024 * 1024))   // range_list 单位 2MiB
            return ranges.contains { $0.0 <= u && u < $0.1 }
        }
    }

    static func ipv6Str(_ bytes: [UInt8]) -> String? {
        var addr = in6_addr()
        withUnsafeMutableBytes(of: &addr) { dst in dst.copyBytes(from: bytes) }
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let ok = withUnsafePointer(to: &addr) { inet_ntop(AF_INET6, $0, &buf, socklen_t(INET6_ADDRSTRLEN)) }
        return ok == nil ? nil : String(cString: buf)
    }

    static func parsePeer(_ b: [UInt8]) throws -> PcdnPeer {
        var p = PcdnPeer()
        for f in try pbParse(b) {
            switch f.num {
            case 1: p.peerid = hexStr(f.b ?? [])
            case 2:
                let u = UInt32(truncatingIfNeeded: f.v)
                p.publicIp = "\(u >> 24 & 0xff).\(u >> 16 & 0xff).\(u >> 8 & 0xff).\(u & 0xff)"
            case 4: p.tcpPort = Int(f.v)
            case 6: p.publicPort = Int(f.v)
            case 13: p.resourceVersion = Int64(truncatingIfNeeded: f.v)
            case 14:
                var s = 0, e = 0
                if let rb = f.b {
                    for x in try pbParse(rb) {
                        if x.num == 1 { s = Int(x.v) } else if x.num == 2 { e = Int(x.v) }
                    }
                }
                p.ranges.append((s, e))
            case 15: p.ipType = Int(f.v)
            case 16:
                if let sb = f.b {
                    for x in try pbParse(sb) where x.num == 1 {
                        if let vb = x.b, vb.count == 16 { p.ipv6 = ipv6Str(vb) }
                    }
                }
            case 17: p.ipv6Port = Int(f.v)
            default: break
            }
        }
        return p
    }

    /// POST /seed?uk= → 解密 → peer 列表
    static func queryPeers(fgidHex: String, fileSize: Int64, uk: Int64) throws -> [PcdnPeer] {
        let ts = UInt32(Date().timeIntervalSince1970)
        let seq: UInt32 = 50
        guard let pkt = seedEncode(buildQueryPeer(fgidHex: fgidHex, fileSize: fileSize, uk: uk, ts: ts, seq: seq),
                                   ts: ts, seq: seq) else { throw IOException("seed encode 失败") }
        guard let url = URL(string: "http://\(SEED_HOST)/seed?uk=\(uk)") else { throw IOException("seed URL 非法") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.httpBody = Data(pkt)
        req.setValue(P2SP_UA, forHTTPHeaderField: "User-Agent")
        let (code, data, _) = httpSend(req)
        guard code == 200 else { throw IOException("seed HTTP \(code) \(PcdnClient.lastHttpErr)") }
        guard let plain = seedDecode([UInt8](data)) else { throw IOException("seed 解密失败") }
        var peers: [PcdnPeer] = []
        for f in try pbParse(plain) {
            if f.num == 2, f.b == nil, f.v != 0 { throw IOException("query_peer result=\(f.v)") }
            if f.num == 6, let b = f.b { peers.append(try parsePeer(b)) }
        }
        return peers
    }

    // MARK: - tpdata 拉块

    static func buildTpdataBody(fgidHex: String, offset: Int64, uk: Int64, size: Int) -> [UInt8] {
        let ts = UInt64(Date().timeIntervalSince1970)
        let ukS = String(uk)
        var o: [UInt8] = []
        o += pbStr(1, fgidHex.uppercased())
        o += pbStr(2, ukS)
        o += pbVar(3, UInt64(offset))
        o += pbVar(4, UInt64(size))
        o += pbVar(5, 1)
        o += pbVar(6, 0)
        o += pbStr(8, ukS)
        o += pbVar(9, 9)
        o += pbStr(10, TPDATA_TOKEN)
        o += pbStr(11, P2SP_UA)
        o += pbBytes(13, [])
        o += pbStr(14, "personal")
        o += pbVar(16, TP_F16)
        o += pbVar(17, TP_F17)
        o += pbVar(18, ts)
        o += pbStr(19, "浙江")
        o += pbStr(20, "cmnet")
        o += pbStr(21, "250528")
        o += pbVar(22, 0)
        o += pbVar(23, 120)
        o += pbVar(24, 0xFFFFFFFFFFFFFFFF)
        return o
    }

    struct BlockR { let data: Data; let crcOk: Bool; let keyversion: Int64 }

    /// 取 CDN 补齐直链：视频→ mediainfo dlna（csl=0 满速）；其余→ locatedownload resolve。
    /// 结果缓存在模型里（同一文件的补齐块共用一条链；csl 档位喂给 estCdn 先验）。
    static func ensureCdnLink(t: BFTask, model: SchedModel) throws -> String {
        if !model.cdnLink.isEmpty { return model.cdnLink }
        var link: String
        if BaiduApi.isVideoName(t.name) {
            do {
                link = try BaiduApi.mediaInfo(t.path)
                let csl = BaiduSign.cslOf(link)
                model.noteCsl(csl.isEmpty ? "0" : csl)
            } catch {
                link = try BaiduSign.resolve(t.path)
                model.noteCsl(BaiduSign.cslOf(link))
            }
        } else {
            link = try BaiduSign.resolve(t.path)
            model.noteCsl(BaiduSign.cslOf(link))
        }
        model.cdnLink = link
        return link
    }

    /// 区间级 CDN 补齐（带一次重试：403/timeout 时作废缓存直链 → 重 resolve 再试；1.2.13）。
    static func cdnFillBlock(t: BFTask, blockStart: Int64, size: Int, model: SchedModel) throws -> Data {
        var last: Error? = nil
        for attempt in 0..<2 {
            do { return try cdnFillBlockOnce(t: t, blockStart: blockStart, size: size, model: model) }
            catch {
                last = error
                model.cdnLink = ""
                BaiduSign.invalidateDlinkCache()
                if attempt == 0 { Thread.sleep(forTimeInterval: 0.3) }
            }
        }
        let e: Error = last ?? IOException("cdn 补齐失败")
        throw e
    }

    /// 单次：官方直链（locatedownload，csl=0 或 origin=player csl=1001；视频走 dlna）Range 取 1MiB 明文块。
    static func cdnFillBlockOnce(t: BFTask, blockStart: Int64, size: Int, model: SchedModel) throws -> Data {
        let glink = try ensureCdnLink(t: t, model: model)
        guard !glink.isEmpty, let url = URL(string: glink) else { throw IOException("cdn 补齐: 直链非法") }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        req.setValue(glink.contains("origin=dlna") ? BaiduApi.UA_DL : BaiduSign.appUa(), forHTTPHeaderField: "User-Agent")
        if !BaiduApi.cookie.isEmpty { req.setValue(BaiduApi.cookie, forHTTPHeaderField: "Cookie") }
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        req.setValue("bytes=\(blockStart)-\(blockStart + Int64(size) - 1)", forHTTPHeaderField: "Range")
        let (code, data, _) = httpSend(req)
        if code == 200 && blockStart > 0 { throw IOException("cdn 补齐: Range 被忽略") }
        guard code == 206 || code == 200 else { throw IOException("cdn 补齐 HTTP \(code) \(PcdnClient.lastHttpErr)") }
        guard data.count == size else { throw IOException("cdn 补齐 短读 \(data.count)/\(size)") }
        return data
    }

    /// 双栈回退：默认 host（有 v6 用 v6）；v6 失败且该 peer 有 IPv4（publicIp）→ 换 v4 重试。
    /// 实测纯 IPv4 直连 peer 可用率 ~89%（ip_type=3 26/28、ip_type=1 6/8）→ 无 IPv6 环境 PCDN 也能跑。
    static func fetchBlock(_ p: PcdnPeer, fgidHex: String, offset: Int64, total: Int64, uk: Int64, owner: BFTask? = nil) throws -> BlockR {
        let port4 = p.publicPort != 0 ? p.publicPort : p.tcpPort
        let hasV4 = !p.publicIp.isEmpty && port4 > 0
        do {
            return try fetchBlockAt(p.host, p.port(), fgidHex: fgidHex, offset: offset, total: total, uk: uk, owner: owner)
        } catch {
            if !hasV4 || p.ipv6 == nil { throw error }
            return try fetchBlockAt(p.publicIp, port4, fgidHex: fgidHex, offset: offset, total: total, uk: uk, owner: owner)
        }
    }

    static func fetchBlockAt(_ host: String, _ port: Int, fgidHex: String, offset: Int64, total: Int64, uk: Int64, owner: BFTask? = nil) throws -> BlockR {
        let size = Int(min(BLOCK, total - offset))
        let body = buildTpdataBody(fgidHex: fgidHex, offset: offset, uk: uk, size: size)
        let urlStr = host.contains(":") ? "http://[\(host)]:\(port)/pop/tpdata" : "http://\(host):\(port)/pop/tpdata"
        guard let url = URL(string: urlStr) else { throw IOException("pcdn peer URL 非法") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 8    // 1.2.14: 12→8（对齐 1MiB@128KiB/s 看门狗）
        req.httpBody = Data(body)
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN", forHTTPHeaderField: "Accept-Language")
        req.setValue("bytes=\(offset)-\(offset + Int64(size) - 1)", forHTTPHeaderField: "Range")
        req.setValue("", forHTTPHeaderField: "User-Agent")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        req.setValue(host, forHTTPHeaderField: "Host")
        let (code, data, hdrs) = httpSend(req, owner: owner)
        guard code == 200 else { throw IOException("tpdata HTTP \(code) \(PcdnClient.lastHttpErr)") }
        var crcOk = data.count == size
        if let cs = hdrs["content-crc"], let cv = UInt32(cs) { crcOk = crc32(data) == cv }
        let kv = hdrs["keyversion"].flatMap { Int64($0) } ?? 0
        return BlockR(data: data, crcOk: crcOk, keyversion: kv)
    }

    // MARK: - hedge 对冲竞速（1.2.14）

    struct HedgeOutcome {
        var br: BlockR?      // PCDN 赢
        var cdn: Data?       // CDN 补齐先回
        var cdnSec: Double
    }

    /// 首选 peer 3.5s 无响应 → 并行发同块 CDN 补齐竞速，谁先成功用谁（治 24s 坏节点空窗）
    static let HEDGE_MS: Int = 3500

    static func fetchWithHedge(t: BFTask, p: PcdnPeer, fgidHex: String, offset: Int64, total: Int64, uk: Int64, model: SchedModel) throws -> HedgeOutcome {
        let sem = DispatchSemaphore(value: 0)
        var res: BlockR? = nil
        var err: Error? = nil
        DispatchQueue.global(qos: .utility).async {
            do { res = try fetchBlock(p, fgidHex: fgidHex, offset: offset, total: total, uk: uk, owner: t) }
            catch { err = error }
            sem.signal()
        }
        if sem.wait(timeout: .now() + .milliseconds(HEDGE_MS)) == .success {
            if let r = res { return HedgeOutcome(br: r, cdn: nil, cdnSec: 0) }
            let e: Error = err ?? IOException("pcdn fetch error")
            throw e
        }
        // PCDN 3.5s 没回 → 并行 CDN 补齐
        let sem2 = DispatchSemaphore(value: 0)
        var cdnData: Data? = nil
        let cdnStart = Date().timeIntervalSince1970
        DispatchQueue.global(qos: .utility).async {
            cdnData = try? cdnFillBlock(t: t, blockStart: offset, size: Int(min(BLOCK, total - offset)), model: model)
            sem2.signal()
        }
        while true {
            if t.cancelRequested { throw TaskManager.CanceledError() }
            if t.pauseRequested { throw TaskManager.PausedError() }
            if sem.wait(timeout: .now() + .milliseconds(40)) == .success {
                if let r = res { return HedgeOutcome(br: r, cdn: nil, cdnSec: 0) }
                // PCDN 失败 → 等 CDN 结果
                _ = sem2.wait(timeout: .now() + .seconds(15))
                if let d = cdnData {
                    return HedgeOutcome(br: nil, cdn: d, cdnSec: max(0.001, Date().timeIntervalSince1970 - cdnStart))
                }
                let e: Error = err ?? IOException("hedge: both failed")
                throw e
            }
            if sem2.wait(timeout: .now() + .milliseconds(1)) == .success {
                if let d = cdnData {
                    return HedgeOutcome(br: nil, cdn: d, cdnSec: max(0.001, Date().timeIntervalSince1970 - cdnStart))
                }
                // CDN 也失败 → 继续等 PCDN（sem 轮询）
            }
        }
    }

    /// 最近一次 httpSend 的底层错误（诊断：NSURLError 描述，空=无）
    static var lastHttpErr = ""

    /// PCDN 专用 URLSession：URLSession.shared 每 host 默认只允许 6 条连接，
    /// 8 个 worker 打同一 peer 会排队/等 sem 超时（实测掉速到 KB/s 级）→ 单独开大连接上限的 session
    private static let pcdnSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpMaximumConnectionsPerHost = 16
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 120
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    private static func httpSend(_ req: URLRequest, owner: BFTask? = nil) -> (Int, Data, [String: String]) {
        let sem = DispatchSemaphore(value: 0)
        var code = -1
        var out = Data()
        var hdrs: [String: String] = [:]
        lastHttpErr = ""
        let task = pcdnSession.dataTask(with: req) { d, resp, e in
            if let h = resp as? HTTPURLResponse {
                code = h.statusCode
                for (k, v) in h.allHeaderFields {
                    if let ks = k as? String, let vs = v as? String { hdrs[ks.lowercased()] = vs }
                }
            } else if let e = e as NSError? {
                PcdnClient.lastHttpErr = "err \(e.domain) \(e.code) \(e.localizedDescription)"
            }
            if let d = d { out = d }
            sem.signal()
        }
        activeLock.lock(); activeTasks.append((task, owner)); activeLock.unlock()
        task.resume()
        if sem.wait(timeout: .now() + 8) == .timedOut {
            task.cancel()   // 主动看门狗：8s 拉不完 1MiB（<128KiB/s）→ 掐断换节点（1.2.14: 12→8）
            PcdnClient.lastHttpErr = "sem timeout 8s"
        }
        activeLock.lock(); activeTasks.removeAll { $0.task === task }; activeLock.unlock()
        return (code, out, hdrs)
    }

    // MARK: - 内容密钥（locatedownload eck=1）

    static func encryptKeys(_ path: String) throws -> [[String: Any]] {
        let j = try BaiduSign.locateExt(path)
        var out: [[String: Any]] = []
        if let kl = j["encrypt_key_list"] as? [[String: Any]] { out = kl }
        if out.isEmpty, let k = j["encrypt_key"] as? [String: Any] { out = [k] }
        if out.isEmpty { throw IOException("locatedownload 无 encrypt_key") }
        return out
    }

    static func pickKey(_ keys: [[String: Any]], version: Int64) -> [String: Any]? {
        if let k = keys.first(where: { (($0["version"] as? NSNumber)?.int64Value ?? -1) == version }) { return k }
        return keys.first
    }

    /// AES-256-CTR 逐 8KB slice 解密（key_i=SHA256(keyHex+i)，ctr_i=SHA256(ivHex+i)[:16]）
    static func decryptBlock(_ keyHex: String, _ ivHex: String, offset: Int64, data: Data) throws -> Data {
        let bytes = [UInt8](data)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var pos = 0
        while pos < bytes.count {
            let g = offset + Int64(pos)
            let i = g / 8192
            let inSlice = Int(g % 8192)
            let k = sha256(keyHex + String(i))
            let ctr = Array(sha256(ivHex + String(i)).prefix(16))
            let take = min(8192 - inSlice, bytes.count - pos)
            guard let seg = aesCtr(key: k, ctr: ctr, data: Array(bytes[pos..<(pos + take)]), skip: inSlice) else {
                throw IOException("pcdn 解密失败")
            }
            out += seg
            pos += take
        }
        return Data(out)
    }

    // MARK: - 主循环：PCDN 分块下载（多连接并行）

    static func pkey(_ p: PcdnPeer) -> String { "\(p.host):\(p.port())" }

    /// 候选 peer：lastPeer 优先，其余覆盖本块的按「历史速度分」从高到低（未知=SCORE_DEFAULT）；冷却中跳过；空则全量兜底
    static func candidates(_ peers: [PcdnPeer], _ coolUntil: [String: Double], _ score: [String: Double],
                           _ blockIdx: Int64, _ lastPeer: PcdnPeer?) -> [PcdnPeer] {
        let now = Date().timeIntervalSince1970
        func cooling(_ k: String) -> Bool { (coolUntil[k] ?? 0) > now }
        var cand: [PcdnPeer] = []
        if let lp = lastPeer, lp.covers(blockIdx), !cooling(pkey(lp)) { cand.append(lp) }
        var rest: [PcdnPeer] = []
        for p in peers where p.covers(blockIdx) {
            if cooling(pkey(p)) { continue }
            if cand.contains(where: { pkey($0) == pkey(p) }) { continue }
            if rest.contains(where: { pkey($0) == pkey(p) }) { continue }
            rest.append(p)
        }
        rest.sort { (score[pkey($0)] ?? SCORE_DEFAULT) > (score[pkey($1)] ?? SCORE_DEFAULT) }
        cand.append(contentsOf: rest)
        if cand.isEmpty {
            for p in peers where !cand.contains(where: { pkey($0) == pkey(p) }) { cand.append(p) }
        }
        return cand
    }

    /// 从 offset 起顺序拉块解密写入 fh。PARALLEL 个 worker 并行（各自 keep-alive、同 peer 优先），
    /// 块用共享计数器动态分配；失败节点进 bad 表；全候选失败 → 重调度一次重试。
    /// pause/cancel 抛 PausedError/CanceledError（TaskManager.abortActiveStreamer → cancelAll 打断在途请求）。
    final class KeysBox { var keys: [[String: Any]]? = nil; var err: Error? = nil }

    static func stream(t: BFTask, fh: FileHandle, offset: Int64, total: Int64, fgidHex: String) throws {
        // 1.2.26: 启动链并行预热 — encryptKeys 与 uk+seed 并发（原来全串行 3s+ → ~1.5s）
        let keysSem = DispatchSemaphore(value: 0)
        let keysBox = KeysBox()
        DispatchQueue.global(qos: .utility).async {
            do { keysBox.keys = try encryptKeys(t.path) } catch { keysBox.err = error }
            keysSem.signal()
        }
        let uk = try getUk()
        if t.pauseRequested { throw TaskManager.PausedError() }
        var firstPeersOpt: [PcdnPeer]? = nil
        var qerr: Error? = nil
        for qi in 0..<2 {                                   // seed 偶发超时/抖动 → 重试一次（1.2.13）
            do { firstPeersOpt = try queryPeers(fgidHex: fgidHex, fileSize: total, uk: uk); break }
            catch { qerr = error; if qi == 0 { Thread.sleep(forTimeInterval: 0.4) } }
        }
        guard let firstPeers = firstPeersOpt else {
            let e: Error = qerr ?? IOException("pcdn 无可用节点")
            throw e
        }
        if firstPeers.isEmpty { throw IOException("pcdn 无可用节点") }
        if t.pauseRequested { throw TaskManager.PausedError() }
        keysSem.wait()
        if t.pauseRequested { throw TaskManager.PausedError() }
        if let ke = keysBox.err { throw ke }
        let keys = keysBox.keys ?? []

        let firstBlock = offset / BLOCK
        let lastBlock = (total - 1) / BLOCK
        let nw = min(PARALLEL, Int(lastBlock - firstBlock + 1))
        let shared = PcdnSharedState(next: firstBlock, peers: firstPeers)
        shared.doneBits = [Bool](repeating: false, count: Int(lastBlock - firstBlock + 1))
        shared.contigNext = firstBlock
        // 深度调度小模型 + 先验：探一次 CDN 补齐直链（1.2.26: 独立后台线程，不阻塞 worker 启动）
        DispatchQueue.global(qos: .utility).async { _ = try? ensureCdnLink(t: t, model: shared.model) }
        let streamT0 = Date().timeIntervalSince1970

        let group = DispatchGroup()
        for _ in 0..<nw {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { group.leave() }
                var lastPeer: PcdnPeer? = nil
                while true {
                    if shared.getFailure() != nil { return }
                    if t.cancelRequested { shared.setFailure(TaskManager.CanceledError()); return }
                    if t.pauseRequested { shared.setFailure(TaskManager.PausedError()); return }
                    shared.lock.lock()
                    let b = shared.next
                    shared.next += 1
                    shared.lock.unlock()
                    if b > lastBlock { return }
                    let blockStart = b * BLOCK

                    var got: BlockR? = nil
                    var hedgePlain: Data? = nil   // ★ 1.2.14 hedge：CDN 补齐竞速先回的数据
                    var lastErr = ""
                    // 深度调度小模型：覆盖计数 + 代价判定（cov=0 空档 / estP 远慢于 estC → 直接 CDN 补齐）
                    shared.lock.lock()
                    let cov = PcdnClient.coverCount(shared.peers, b)
                    let ch = PcdnClient.chunkOf(b, total)
                    let probe = (b & 31) == 0
                    let posFrac = Double(b) / Double(max(1, (total + PcdnClient.BLOCK - 1) / PcdnClient.BLOCK))
                    let skipPcdn = cov == 0 || (!probe && shared.model.preferCdn(ch, cov, posFrac))
                    let budgetMs = max(2500.0, min(12000.0, Double(PcdnClient.BLOCK) * 2500.0 / max(shared.model.estPcdn(ch), 64000.0)))
                    shared.lock.unlock()
                    let deadline = Date().timeIntervalSince1970 + budgetMs / 1000.0
                    for attempt in 0..<((cov > 0 && !skipPcdn) ? 2 : 0) where got == nil && hedgePlain == nil {
                        if Date().timeIntervalSince1970 > deadline { break }
                        if attempt == 1 {
                            // 候选全灭 → 重调度一次（全局共享）+ 清坏点表再试
                            shared.lock.lock()
                            let doRequery = !shared.requeried
                            shared.requeried = true
                            shared.coolUntil.removeAll()
                            shared.lock.unlock()
                            if doRequery {
                                do {
                                    let np = try queryPeers(fgidHex: fgidHex, fileSize: total, uk: uk)
                                    if !np.isEmpty { shared.lock.lock(); shared.peers = np; shared.lock.unlock() }
                                } catch { lastErr = "\(error)" }
                            }
                        }
                        shared.lock.lock()
                        let peersSnap = shared.peers
                        let coolSnap = shared.coolUntil
                        let scoreSnap = shared.score
                        shared.lock.unlock()
                        let cand = candidates(peersSnap, coolSnap, scoreSnap, b, lastPeer)
                        var tried = 0
                        for p in cand {
                            if shared.getFailure() != nil { return }
                            if tried >= 6 { break }
                            if Date().timeIntervalSince1970 > deadline { break }
                            tried += 1
                            let tb = Date().timeIntervalSince1970
                            do {
                                var br: BlockR
                                if tried == 1 {
                                    // ★ 1.2.14 hedge：首选 peer 3.5s 没回 → 并行 CDN 补齐竞速，谁先成功用谁
                                    let ho = try fetchWithHedge(t: t, p: p, fgidHex: fgidHex, offset: blockStart, total: total, uk: uk, model: shared.model)
                                    if let cd = ho.cdn {
                                        hedgePlain = cd
                                        shared.lock.lock()
                                        shared.model.noteCdn(Double(cd.count) / max(0.001, ho.cdnSec))
                                        shared.cdnBlocks += 1
                                        shared.cdnBytes += Int64(cd.count)
                                        let cslNow = shared.model.cdnCsl
                                        shared.lock.unlock()
                                        PcdnClient.blockLog("C,\(Int(Date().timeIntervalSince1970 * 1000)),\(b),\(ch),\(cov),hedge,\(Int(ho.cdnSec * 1000)),\(cd.count),\(cslNow)")
                                        break
                                    }
                                    br = ho.br!
                                } else {
                                    br = try fetchBlock(p, fgidHex: fgidHex, offset: blockStart, total: total, uk: uk, owner: t)
                                }
                                let fel = max(0.001, Date().timeIntervalSince1970 - tb)
                                let bps = Double(br.data.count) / fel
                                if !br.crcOk {
                                    lastErr = "crc"
                                    shared.lock.lock(); shared.coolUntil[pkey(p)] = Date().timeIntervalSince1970 + 60; shared.lock.unlock()
                                    PcdnClient.blockLog("B,\(Int(Date().timeIntervalSince1970 * 1000)),\(b),\(ch),\(cov),\(p.publicIp),\(p.ipType),0,\(Int(fel * 1000)),crc,\(br.data.count)")
                                    continue
                                }
                                // 速度分 EWMA + 慢节点（<128KiB/s）冷却 60s（本块仍用）+ 小模型学习
                                shared.lock.lock()
                                let oldSc = shared.score[pkey(p)]
                                shared.score[pkey(p)] = oldSc == nil ? bps : (oldSc! * 0.6 + bps * 0.4)
                                shared.model.notePcdn(ch, bps)
                                shared.pcdnBlocks += 1
                                shared.pcdnBytes += Int64(br.data.count)
                                shared.lock.unlock()
                                if bps < SLOW_BPS {
                                    shared.lock.lock(); shared.coolUntil[pkey(p)] = Date().timeIntervalSince1970 + 60; shared.lock.unlock()
                                }
                                PcdnClient.blockLog("B,\(Int(Date().timeIntervalSince1970 * 1000)),\(b),\(ch),\(cov),\(p.publicIp),\(p.ipType),0,\(Int(fel * 1000)),ok,\(br.data.count)")
                                got = br
                                lastPeer = p
                                break
                            } catch {
                                if t.cancelRequested { shared.setFailure(TaskManager.CanceledError()); return }
                                if t.pauseRequested { shared.setFailure(TaskManager.PausedError()); return }
                                lastErr = "\(error)"
                                shared.lock.lock(); shared.coolUntil[pkey(p)] = Date().timeIntervalSince1970 + 60; shared.lock.unlock()
                                PcdnClient.blockLog("B,\(Int(Date().timeIntervalSince1970 * 1000)),\(b),\(ch),\(cov),\(p.publicIp),\(p.ipType),0,\(Int(max(0.001, Date().timeIntervalSince1970 - tb) * 1000)),fail,\(PcdnClient.csvSafe("\(error)"))")
                            }
                        }
                    }
                    let plain: Data
                    if let hp = hedgePlain {
                        plain = hp
                    } else if let br = got {
                        guard let key = pickKey(keys, version: br.keyversion),
                              let keyHex = key["key"] as? String, let ivHex = key["algorithm_iv"] as? String,
                              !keyHex.isEmpty, !ivHex.isEmpty else {
                            shared.setFailure(IOException("pcdn 密钥缺失"))
                            return
                        }
                        do { plain = try decryptBlock(keyHex, ivHex, offset: blockStart, data: br.data) }
                        catch { shared.setFailure(error); return }
                    } else {
                        // ★ 区间级混合：这一块 PCDN 拿不到（空档 / 模型判慢 / 候选全灭）→ 只这一块用官方直链 CDN 补齐，
                        //   后续块继续走 PCDN（不再整体降级到通用路线）
                        do {
                            let tc = Date().timeIntervalSince1970
                            plain = try cdnFillBlock(t: t, blockStart: blockStart, size: Int(min(BLOCK, total - blockStart)), model: shared.model)
                            let cms = max(0.001, Date().timeIntervalSince1970 - tc)
                            shared.lock.lock()
                            shared.model.noteCdn(Double(plain.count) / cms)   // ★ 小模型学习：CDN 补齐实测速度
                            shared.cdnBlocks += 1
                            shared.cdnBytes += Int64(plain.count)
                            let cslNow = shared.model.cdnCsl
                            shared.lock.unlock()
                            PcdnClient.blockLog("C,\(Int(Date().timeIntervalSince1970 * 1000)),\(b),\(ch),\(cov),\(cov == 0 ? "gap" : (skipPcdn ? "model" : "fill")),\(Int(cms * 1000)),\(plain.count),\(cslNow)")
                        } catch {
                            shared.setFailure(IOException("pcdn 拉块失败: \(lastErr)；cdn 补齐: \(error)"))
                            return
                        }
                    }
                    let lo = max(offset, blockStart)
                    let hi = min(total, blockStart + Int64(plain.count))
                    let from = Int(lo - blockStart)
                    let len = Int(hi - lo)
                    if len <= 0 { continue }
                    shared.lock.lock()
                    do {
                        try fh.seek(toOffset: UInt64(lo))
                        try fh.write(contentsOf: plain.subdata(in: from..<(from + len)))
                        shared.written += Int64(len)
                        shared.doneBits[Int(b - firstBlock)] = true
                        while shared.contigNext <= lastBlock && shared.doneBits[Int(shared.contigNext - firstBlock)] {
                            shared.contigNext += 1
                        }
                        shared.lock.unlock()
                    } catch {
                        shared.lock.unlock()
                        shared.setFailure(error)
                        return
                    }
                }
            }
        }

        // 主线程：进度/速度 EMA（500ms 节拍）+ pause/cancel 打断在途请求
        // （不再做「整体慢→切通用路线」：PCDN 时大时小、后段常飞快；拉不到的单块由 CDN 补齐）
        var lastT = Date().timeIntervalSince1970
        var lastBytes = offset
        while group.wait(timeout: .now() + 0.1) == .timedOut {
            if t.cancelRequested { shared.setFailure(TaskManager.CanceledError()) }
            if t.pauseRequested { shared.setFailure(TaskManager.PausedError()) }
            if shared.getFailure() != nil { cancelAll(t) }
            let now = Date().timeIntervalSince1970
            if now - lastT >= 0.5 {
                shared.lock.lock(); let cur = offset + shared.written; shared.lock.unlock()
                t.done = cur
                let inst = Double(cur - lastBytes) / (now - lastT)
                t.speed = t.speed <= 0 ? Int64(inst) : Int64(Double(t.speed) * 0.6 + inst * 0.4)
                lastT = now
                lastBytes = cur
            }
        }
        shared.lock.lock(); let finalDone = offset + shared.written; let contig = shared.contigNext; shared.lock.unlock()
        t.done = finalDone   // 收尾对账（最后一个 500ms 节拍可能没覆盖到 100%）
        t.speed = 0
        shared.lock.lock()
        let pb = shared.pcdnBlocks, cb = shared.cdnBlocks, pby = shared.pcdnBytes, cby = shared.cdnBytes
        let cslNow = shared.model.cdnCsl
        shared.lock.unlock()
        PcdnClient.blockLog("T,\(Int(Date().timeIntervalSince1970 * 1000)),\(PcdnClient.csvSafe(t.saveName.isEmpty ? t.name : t.saveName)),\(total),\(Int((Date().timeIntervalSince1970 - streamT0) * 1000)),\(pb),\(cb),\(pby),\(cby),\(shared.getFailure() == nil ? "ok" : "fail"),\(cslNow)")
        if let e = shared.getFailure() {
            // 失败/暂停/降级：.part 截回「连续完整」前缀（并行写块跳号留洞 → 续传/降级后文件损坏）
            let contigEnd = max(offset, min(total, contig * BLOCK))
            try? fh.truncate(atOffset: UInt64(contigEnd))
            t.done = contigEnd
            throw e
        }
    }
}

/// PcdnClient.stream 的并行 worker 共享状态
private final class PcdnSharedState {
    let lock = NSLock()
    var next: Int64
    var written: Int64 = 0
    var failure: Error? = nil
    var peers: [PcdnClient.PcdnPeer]
    var coolUntil: [String: Double] = [:]   // 节点 → 冷却截止（epoch 秒；慢/失败 60s）
    var score: [String: Double] = [:]       // 节点 → EWMA 速度分（bytes/s）
    var doneBits: [Bool] = []               // 已完成块位图（连续前缀对账）
    var contigNext: Int64 = 0
    var requeried = false
    // 深度调度小模型 + 块级统计（收尾汇总写 pcdn_blocks.log）
    let model = PcdnClient.SchedModel()
    var pcdnBlocks: Int64 = 0
    var cdnBlocks: Int64 = 0
    var pcdnBytes: Int64 = 0
    var cdnBytes: Int64 = 0

    init(next: Int64, peers: [PcdnClient.PcdnPeer]) {
        self.next = next
        self.peers = peers
    }

    func setFailure(_ e: Error) {
        lock.lock()
        if failure == nil { failure = e }
        lock.unlock()
    }

    func getFailure() -> Error? {
        lock.lock(); defer { lock.unlock() }
        return failure
    }
}
