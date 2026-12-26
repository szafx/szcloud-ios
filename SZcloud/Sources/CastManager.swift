import Foundation
import UIKit

/// DLNA 投屏（2026-12-26 新增）：
/// SSDP 发现局域网 MediaRenderer → AVTransport SetAVTransportURI + Play。
/// 百度网盘直链要带 Cookie/Referer → App 内起临时 HTTP 代理（0.0.0.0:<port>）把带鉴权的转发给电视；
/// 本地文件也能投（同一个代理走 FileHandle + Range）。
final class CastManager: ObservableObject {
    static let shared = CastManager()

    struct Device: Identifiable, Equatable {
        let id: String
        let name: String
        let control: URL
    }

    enum Source {
        case http(String, [String: String])   // url + 附加请求头（Cookie/Referer/UA）
        case file(String)
    }

    @Published var devices: [Device] = []
    @Published var discovering = false
    @Published var castingName: String? = nil

    private var proxy: CastProxy? = nil
    private var castingDevice: Device? = nil
    private let work = DispatchQueue(label: "cast.work")

    private init() {}

    // MARK: - 发现

    func discover() {
        if discovering { return }
        discovering = true
        devices = []
        work.async { [weak self] in
            var found = CastDiscovery.ssdp(timeout: 2.5)
            if found.isEmpty {
                // SSDP 组播没人回应（雷鸟/TCL 的 DMR 只开 HTTP 端口、不答 M-SEARCH）→ 扫局域网兜底
                found = CastDiscovery.subnetScan()
            }
            DispatchQueue.main.async {
                self?.devices = found
                self?.discovering = false
            }
        }
    }

    /// 手动添加：用户输入电视 IP → 常见 DLNA 端口探测
    func addManual(_ text: String) {
        let host = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !discovering else { return }
        discovering = true
        work.async { [weak self] in
            let ports = [16574, 49152, 49153, 49154, 9197, 1400, 8060, 8008, 8009, 80, 8080, 5000]
            let d = CastDiscovery.probeHost(host, ports: ports, timeout: 1.0)
            DispatchQueue.main.async {
                self?.discovering = false
                if let d = d {
                    if !(self?.devices.contains(where: { $0.id == d.id }) ?? false) {
                        self?.devices.insert(d, at: 0)
                    }
                    AppModel.shared.showToast("已找到 \(d.name)")
                } else {
                    AppModel.shared.showToast("没在 \(host) 上找到 DLNA 服务")
                }
            }
        }
    }

    // MARK: - 投屏

    /// 开始投屏：起代理 → SetAVTransportURI → Play。completion 在主线程回调。
    func cast(to device: Device, source: Source, title: String, completion: @escaping (Bool, String) -> Void) {
        work.async { [weak self] in
            guard let self = self else { return }
            self.stopProxyLocked()
            let px = CastProxy(source: source)
            guard px.start(), let ip = CastProxy.localIP() else {
                px.stop()
                DispatchQueue.main.async { completion(false, "本地代理启动失败") }
                return
            }
            self.proxy = px
            let url = "http://\(ip):\(px.port)/video"
            let ok1 = CastSoap.setURI(device.control, url: url, title: title)
            let ok2 = ok1 && CastSoap.play(device.control)
            DispatchQueue.main.async {
                if ok2 {
                    self.castingDevice = device
                    self.castingName = device.name
                    // 投屏期间静音保活：App 退后台/锁屏时本地代理不被挂起（否则电视断流）
                    AudioKeepAlive.shared.setCastHold(true)
                    completion(true, "已投屏到 \(device.name)")
                } else {
                    px.stop()
                    if self.proxy === px { self.proxy = nil }
                    completion(false, ok1 ? "电视未响应 Play" : "电视拒绝播放（SetAVTransportURI 失败）")
                }
            }
        }
    }

    func stopCast() {
        guard let d = castingDevice else {
            work.async { [weak self] in self?.stopProxyLocked() }
            DispatchQueue.main.async { AudioKeepAlive.shared.setCastHold(false) }
            return
        }
        work.async { [weak self] in
            _ = CastSoap.soap(d.control, action: "Stop", args: "<InstanceID>0</InstanceID>")
            self?.stopProxyLocked()
            DispatchQueue.main.async {
                self?.castingDevice = nil
                self?.castingName = nil
                AudioKeepAlive.shared.setCastHold(false)
            }
        }
    }

    /// 在 work 队列上调用
    private func stopProxyLocked() {
        proxy?.stop()
        proxy = nil
    }
    // 注：手机只投屏不控制（用户要求）——不提供播放/暂停/进度遥控；只有用户点「停止投屏」才发 AVTransport Stop。
}

// MARK: - SSDP 发现 + 描述 XML 解析

enum CastDiscovery {
    static func ssdp(timeout: TimeInterval) -> [CastManager.Device] {
        signal(SIGPIPE, SIG_IGN)
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        if fd < 0 { return [] }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = CFSwapInt16HostToBig(1900)
        addr.sin_addr = in_addr(s_addr: inet_addr("239.255.255.250"))
        // 多发几种 ST：有些设备只回 rootdevice / ssdp:all
        for st in ["urn:schemas-upnp-org:device:MediaRenderer:1", "upnp:rootdevice", "ssdp:all"] {
            let msg = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: \(st)\r\n\r\n"
            _ = msg.withCString { p in
                sendto(fd, p, strlen(p), 0,
                       withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { $0 } },
                       socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        var seen = Set<String>()
        var out: [CastManager.Device] = []
        var replies = 0
        let deadline = Date().addingTimeInterval(timeout)
        var buf = [UInt8](repeating: 0, count: 4096)
        var from = sockaddr_in()
        var flen = socklen_t(MemoryLayout<sockaddr_in>.size)
        while Date() < deadline {
            let n = recvfrom(fd, &buf, buf.count, 0,
                             withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { $0 } },
                             &flen)
            if n <= 0 { continue }
            replies += 1
            let s = String(bytes: buf[0..<n], encoding: .utf8) ?? ""
            var loc: String? = nil
            for line in s.components(separatedBy: "\r\n") {
                if line.lowercased().hasPrefix("location:") {
                    loc = String(line.dropFirst(9)).trimmingCharacters(in: .whitespaces)
                }
            }
            guard let loc = loc, !seen.contains(loc), let locURL = URL(string: loc) else { continue }
            seen.insert(loc)
            if let dev = describe(location: locURL) { out.append(dev) }
        }
        PlayerDiag.log("ssdp: replies=\(replies) devices=\(out.count)")
        return out
    }

    // ---- 子网探测（SSDP 组播不通时的兜底：雷鸟/TCL 的 DMR 只开 HTTP 16574 端口、不答 M-SEARCH）----

    static func subnetScan() -> [CastManager.Device] {
        guard let (ip, mask) = localIPCidr() else { return [] }
        let hosts = hostsInSubnet(ip: ip, mask: mask)
        let ports = [16574, 49152, 49153]
        let sem = DispatchSemaphore(value: 48)
        let lock = NSLock()
        var out: [CastManager.Device] = []
        let group = DispatchGroup()
        for h in hosts {
            sem.wait()
            group.enter()
            DispatchQueue.global().async {
                if let d = probeHost(h, ports: ports, timeout: 0.7) {
                    lock.lock()
                    if !out.contains(where: { $0.id == d.id }) { out.append(d) }
                    lock.unlock()
                }
                sem.signal()
                group.leave()
            }
        }
        group.wait()
        PlayerDiag.log("subnetScan: \(hosts.count) hosts → \(out.count) devices")
        return out
    }

    /// 探一台主机的若干端口，看 / 是不是 UPnP description（有 AVTransport 才算）
    static func probeHost(_ host: String, ports: [Int], timeout: TimeInterval) -> CastManager.Device? {
        for p in ports {
            guard let u = URL(string: "http://\(host):\(p)/") else { continue }
            guard let data = httpGetData(u, timeout: timeout) else { continue }
            if let d = parseDescription(data: data, base: u) { return d }
        }
        return nil
    }

    static func parseDescription(data: Data, base: URL) -> CastManager.Device? {
        guard let xml = String(data: data, encoding: .utf8), xml.contains("AVTransport") else { return nil }
        let name = tag(xml, "friendlyName") ?? base.host ?? "电视"
        let urlBase = tag(xml, "URLBase").flatMap { URL(string: $0) } ?? base
        guard let ctl = avTransportControl(xml: xml, base: urlBase) else { return nil }
        return CastManager.Device(id: base.absoluteString, name: name, control: ctl)
    }

    static func localIPCidr() -> (String, String)? {
        var addrs: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&addrs) == 0, let first = addrs else { return nil }
        defer { freeifaddrs(addrs) }
        var found: (String, String)? = nil
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let a = cur {
            let p = a.pointee
            if let sa = p.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), let nm = p.ifa_netmask {
                let name = String(cString: p.ifa_name)
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    var mhost = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(nm, socklen_t(nm.pointee.sa_len), &mhost, socklen_t(mhost.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let mask = String(cString: mhost)
                        let priv = ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.")
                        if name == "en0" && priv { return (ip, mask) }
                        if priv && found == nil { found = (ip, mask) }
                    }
                }
            }
            cur = p.ifa_next
        }
        return found
    }

    static func ipv4ToU32(_ s: String) -> UInt32? {
        let parts = s.split(separator: ".")
        guard parts.count == 4 else { return nil }
        var r: UInt32 = 0
        for p in parts {
            guard let v = UInt32(p), v <= 255 else { return nil }
            r = (r << 8) | v
        }
        return r
    }

    static func u32ToIPv4(_ v: UInt32) -> String {
        "\(v >> 24).\((v >> 16) & 0xFF).\((v >> 8) & 0xFF).\(v & 0xFF)"
    }

    static func hostsInSubnet(ip: String, mask: String) -> [String] {
        guard let ipN = ipv4ToU32(ip), let maskN = ipv4ToU32(mask) else { return [] }
        let net = ipN & maskN
        let bcast = net | ~maskN
        if bcast <= net { return [] }
        var out: [String] = []
        var x = net &+ 1
        while x < bcast && out.count < 512 {
            out.append(u32ToIPv4(x))
            x &+= 1
        }
        return out
    }

    private static func describe(location: URL) -> CastManager.Device? {
        guard let data = httpGetData(location) else { return nil }
        let xml = String(data: data, encoding: .utf8) ?? ""
        let name = tag(xml, "friendlyName") ?? location.host ?? "电视"
        // 找 <service> 块里 serviceType 含 AVTransport 的 controlURL
        guard let ctl = avTransportControl(xml: xml, base: location) else { return nil }
        return CastManager.Device(id: location.absoluteString, name: name, control: ctl)
    }

    private static func tag(_ xml: String, _ name: String) -> String? {
        guard let r = xml.range(of: "<\(name)>"), let e = xml.range(of: "</\(name)>", range: r.upperBound..<xml.endIndex) else { return nil }
        let v = xml[r.upperBound..<e.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    private static func avTransportControl(xml: String, base: URL) -> URL? {
        guard let re = try? NSRegularExpression(pattern: "<service>(.*?)</service>", options: [.dotMatchesLineSeparators]) else { return nil }
        let ns = xml as NSString
        for m in re.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
            let block = ns.substring(with: m.range(at: 1))
            guard block.contains("AVTransport") else { continue }
            if let c = tag(block, "controlURL"), let u = URL(string: c.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: base) {
                return u.absoluteURL
            }
        }
        return nil
    }

    static func httpGetData(_ url: URL, timeout: TimeInterval = 6) -> Data? {
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        let sem = DispatchSemaphore(value: 0)
        var out: Data? = nil
        URLSession.shared.dataTask(with: req) { data, _, _ in
            out = data
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + timeout + 1)
        return out
    }
}

// MARK: - AVTransport SOAP

enum CastSoap {
    static let svc = "urn:schemas-upnp-org:service:AVTransport:1"

    @discardableResult
    static func soap(_ control: URL, action: String, args: String) -> Bool {
        let body = "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
            + "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">"
            + "<s:Body><u:\(action) xmlns:u=\"\(svc)\">\(args)</u:\(action)></s:Body></s:Envelope>"
        var req = URLRequest(url: control)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("\"\(svc)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        req.httpBody = body.data(using: .utf8)
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            ok = (resp as? HTTPURLResponse)?.statusCode == 200
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 12)
        return ok
    }

    static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func setURI(_ control: URL, url: String, title: String) -> Bool {
        let didl = "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" "
            + "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">"
            + "<item id=\"1\" parentID=\"0\" restricted=\"1\">"
            + "<dc:title>\(xmlEscape(title))</dc:title>"
            + "<upnp:class>object.item.videoItem</upnp:class>"
            + "<res protocolInfo=\"http-get:*:video/mp4:*\">\(xmlEscape(url))</res>"
            + "</item></DIDL-Lite>"
        return soap(control, action: "SetAVTransportURI",
                    args: "<InstanceID>0</InstanceID><CurrentURI>\(xmlEscape(url))</CurrentURI>"
                        + "<CurrentURIMetaData>\(xmlEscape(didl))</CurrentURIMetaData>")
    }

    static func play(_ control: URL) -> Bool {
        soap(control, action: "Play", args: "<InstanceID>0</InstanceID><Speed>1</Speed>")
    }
}

// MARK: - 本地 HTTP 代理（把带鉴权的流转给电视）

final class CastProxy {
    private let source: CastManager.Source
    private var listenFD: Int32 = -1
    private(set) var port: UInt16 = 0
    private var stopped = false

    init(source: CastManager.Source) { self.source = source }

    func start() -> Bool {
        signal(SIGPIPE, SIG_IGN)
        listenFD = socket(AF_INET, SOCK_STREAM, 0)
        if listenFD < 0 { return false }
        var yes: Int32 = 1
        setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let br = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if br != 0 { close(listenFD); listenFD = -1; return false }
        var got = sockaddr_in()
        var glen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &got) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listenFD, $0, &glen) }
        }
        port = UInt16(bigEndian: got.sin_port)
        if listen(listenFD, 8) != 0 { close(listenFD); listenFD = -1; return false }
        Thread.detachNewThread { [weak self] in self?.acceptLoop() }
        return port != 0
    }

    func stop() {
        stopped = true
        if listenFD >= 0 { close(listenFD); listenFD = -1 }
    }

    private func acceptLoop() {
        while !stopped {
            let fd = accept(listenFD, nil, nil)
            if fd < 0 { if stopped { break }; continue }
            var tv = timeval(tv_sec: 15, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.handle(fd) }
        }
    }

    private func handle(_ fd: Int32) {
        var req = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while req.count < 16384 {
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            req.append(contentsOf: buf[0..<n])
            if let s = String(data: req, encoding: .utf8), s.contains("\r\n\r\n") { break }
        }
        let head = String(data: req, encoding: .utf8) ?? ""
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        let method = parts.count > 0 ? String(parts[0]) : "GET"
        var range: String? = nil
        for l in lines.dropFirst() {
            if l.lowercased().hasPrefix("range:") {
                range = String(l.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            }
        }
        switch source {
        case .http(let url, let headers):
            streamHTTP(fd, method: method, range: range, url: url, headers: headers)
        case .file(let path):
            streamFile(fd, method: method, range: range, path: path)
        }
    }

    // ---- 本地文件 ----

    private func streamFile(_ fd: Int32, method: String, range: String?, path: String) {
        guard let fh = FileHandle(forReadingAtPath: path) else {
            writeAll(fd, Data("HTTP/1.1 404 Not Found\r\nConnection: close\r\n\r\n".utf8))
            close(fd)
            return
        }
        defer { try? fh.close() }
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        var start: Int64 = 0
        var end: Int64 = size - 1
        var partial = false
        if let r = range, let (s, e) = CastProxy.parseRange(r, size: size) {
            start = s; end = e; partial = true
        }
        if end < start { end = start }
        let len = max(0, end - start + 1)
        var hdr = "HTTP/1.1 \(partial ? "206 Partial Content" : "200 OK")\r\n"
        hdr += "Content-Type: video/mp4\r\nAccept-Ranges: bytes\r\nContent-Length: \(len)\r\n"
        if partial { hdr += "Content-Range: bytes \(start)-\(end)/\(size)\r\n" }
        hdr += "Connection: close\r\n\r\n"
        writeAll(fd, Data(hdr.utf8))
        if method != "HEAD" && len > 0 {
            fh.seek(toFileOffset: UInt64(start))
            var remain = len
            while remain > 0 && !stopped {
                let chunk = fh.readData(ofLength: Int(min(Int64(262144), remain)))
                if chunk.isEmpty { break }
                writeAll(fd, chunk)
                remain -= Int64(chunk.count)
            }
        }
        close(fd)
    }

    // ---- 网络直链（带 Cookie 等头）----

    private func streamHTTP(_ fd: Int32, method: String, range: String?, url: String, headers: [String: String]) {
        guard let u = URL(string: url) else { close(fd); return }
        var req = URLRequest(url: u)
        req.httpMethod = "GET"
        req.timeoutInterval = 30
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let r = range { req.setValue(r, forHTTPHeaderField: "Range") }
        let relay = CastRelay(fd: fd, headOnly: method == "HEAD")
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        let sess = URLSession(configuration: cfg, delegate: relay, delegateQueue: nil)
        relay.session = sess
        let task = sess.dataTask(with: req)
        relay.task = task
        task.resume()
    }

    // ---- 工具 ----

    static func parseRange(_ r: String, size: Int64) -> (Int64, Int64)? {
        // "bytes=start-end" / "bytes=start-" / "bytes=-suffix"
        guard let eq = r.range(of: "=") else { return nil }
        let spec = r[eq.upperBound...].trimmingCharacters(in: .whitespaces)
        let seg = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard seg.count == 2 else { return nil }
        let left = String(seg[0]).trimmingCharacters(in: .whitespaces)
        let right = String(seg[1]).trimmingCharacters(in: .whitespaces)
        if left.isEmpty {
            guard let n = Int64(right) else { return nil }
            let s = max(0, size - n)
            return (s, size - 1)
        }
        guard let s = Int64(left) else { return nil }
        var e = size - 1
        if !right.isEmpty, let v = Int64(right) { e = min(v, size - 1) }
        if s > size - 1 { return nil }
        return (max(0, s), e)
    }

    static func localIP() -> String? {
        var addrs: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&addrs) == 0, let first = addrs else { return nil }
        defer { freeifaddrs(addrs) }
        var fallback: String? = nil
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let a = cur {
            let p = a.pointee
            if let sa = p.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: p.ifa_name)
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if name == "en0" && !ip.hasPrefix("169.254") { return ip }
                    if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") {
                        if fallback == nil { fallback = ip }
                    }
                }
            }
            cur = p.ifa_next
        }
        return fallback
    }

    private func writeAll(_ fd: Int32, _ data: Data) {
        CastProxy.writeAll(fd, data)
    }

    fileprivate static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var off = 0
            while off < raw.count {
                let n = write(fd, base.advanced(by: off), raw.count - off)
                if n <= 0 { break }
                off += n
            }
        }
    }
}

/// URLSession 流式中继：上游响应头 → 改写后写给电视 socket，数据块原样转发
final class CastRelay: NSObject, URLSessionDataDelegate {
    private let fd: Int32
    private let headOnly: Bool
    var session: URLSession?
    var task: URLSessionDataTask?
    private var closed = false
    private let lock = NSLock()

    init(fd: Int32, headOnly: Bool) {
        self.fd = fd
        self.headOnly = headOnly
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish()
            return
        }
        var hdr = "HTTP/1.1 \(http.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode))\r\n"
        let ct = http.value(forHTTPHeaderField: "Content-Type") ?? "video/mp4"
        hdr += "Content-Type: \(ct)\r\n"
        if let cl = http.value(forHTTPHeaderField: "Content-Length") { hdr += "Content-Length: \(cl)\r\n" }
        if let cr = http.value(forHTTPHeaderField: "Content-Range") { hdr += "Content-Range: \(cr)\r\n" }
        hdr += "Accept-Ranges: bytes\r\nConnection: close\r\n\r\n"
        CastProxy.writeAll(fd, Data(hdr.utf8))
        completionHandler(headOnly ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if headOnly { return }
        CastProxy.writeAll(fd, data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish()
    }

    private func finish() {
        lock.lock()
        let done = closed
        closed = true
        lock.unlock()
        if done { return }
        close(fd)
        session?.invalidateAndCancel()
        session = nil
    }
}
