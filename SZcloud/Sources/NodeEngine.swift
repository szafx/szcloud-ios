import Foundation
import UIKit
import NodeMobile
import SSZipArchive

/// 内置 Node.js（nodejs-mobile，Node 18.20.4）弹幕引擎：
/// 把 bundle 里的 nodejs-project.zip（danmu_api）解压到 Documents，设 env 后 node_start 起本地服务 127.0.0.1:9322。
/// 与安卓 NodeBridge.java 一一对应（引擎不可用时 App 照常运行，只是没弹幕）。
final class NodeEngine {
    static let shared = NodeEngine()

    static let PORT = 9322
    private static let ASSET_ZIP = "nodejs-project"
    private static let PROJECT_DIR = "nodejs-project"
    private static let MARKER = ".apk_version"

    private(set) var engineReady = false
    private var started = false
    private let readyLock = NSLock()

    private init() {}

    static func docsDir() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static func projectDir() -> URL {
        docsDir().appendingPathComponent(PROJECT_DIR)
    }

    /// 端口是否在听（跨线程可用）
    static func isEngineListening() -> Bool {
        return portOpen()
    }

    private static func portOpen() -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>? = nil
        let portStr = String(PORT)
        if getaddrinfo("127.0.0.1", portStr, &hints, &res) != 0 || res == nil { return false }
        defer { freeaddrinfo(res) }
        let fd = socket(res!.pointee.ai_family, res!.pointee.ai_socktype, res!.pointee.ai_protocol)
        if fd < 0 { return false }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let r = connect(fd, res!.pointee.ai_addr, res!.pointee.ai_addrlen)
        return r == 0
    }

    func start() {
        if started { return }
        started = true
        let t = Thread { [weak self] in self?.boot() }
        t.name = "nodejs-mobile"
        t.start()
    }

    private func apkVersion() -> String {
        let info = Bundle.main.infoDictionary
        let build = (info?["CFBundleVersion"] as? String) ?? "0"
        let ver = (info?["CFBundleShortVersionString"] as? String) ?? "0"
        return "\(ver)-\(build)"
    }

    private func isReady(_ project: URL, _ version: String) -> Bool {
        let marker = project.appendingPathComponent(NodeEngine.MARKER)
        guard let s = try? String(contentsOf: marker, encoding: .utf8) else { return false }
        return s.trimmingCharacters(in: .whitespacesAndNewlines) == version
    }

    private func boot() {
        let fm = FileManager.default
        let project = NodeEngine.projectDir()
        let version = apkVersion()
        do {
            if !isReady(project, version) {
                log("extracting zip")
                toast("首次启动：正在准备弹幕引擎…")
                if fm.fileExists(atPath: project.path) { try? fm.removeItem(at: project) }
                guard let zip = Bundle.main.url(forResource: NodeEngine.ASSET_ZIP, withExtension: "zip") else {
                    log("zip not found in bundle")
                    toast("弹幕引擎资源缺失")
                    return
                }
                let ok = SSZipArchiveCompat.unzip(zip, to: NodeEngine.docsDir())
                if !ok { log("unzip failed"); toast("弹幕引擎解压失败"); return }
                try? version.write(to: project.appendingPathComponent(NodeEngine.MARKER), atomically: true, encoding: .utf8)
                log("extract done")
                toast("弹幕引擎已就绪")
            } else {
                log("project ready")
            }
        } catch {
            log("prepare failed: \(error)")
            toast("弹幕引擎启动失败")
            return
        }

        // 环境变量（对齐安卓 native-lib.cpp 的 set_mobile_env）
        // ⚠ iOS 特意不设 DANMU_NATIVE_FETCH（安卓设 1）：iOS nodejs-mobile 的 V8 无 WASM →
        // Node18 自带 undici fetch 跑不起来；留空 → danmu_api detectNodeFetchDowngrade 自动降级
        // node-fetch v3（纯 JS）→ 弹幕搜索正常。设 1 时上游 HTTP 全挂 → 永远「没有找到弹幕」。
        setenv("DANMU_BIND_HOST", "127.0.0.1", 1)
        setenv("DANMU_MOBILE", "1", 1)
        setenv("DANMU_API_PORT", "9322", 1)
        setenv("DANMU_PROXY_PORT", "5331", 1)
        setenv("HOME", project.path, 1)
        setenv("TMPDIR", project.path, 1)
        FileManager.default.changeCurrentDirectoryPath(project.path)

        // 健康检查线程
        let mon = Thread { [weak self] in
            guard let self = self else { return }
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                if NodeEngine.portOpen() {
                    self.readyLock.lock(); self.engineReady = true; self.readyLock.unlock()
                    self.log("engine ready on 127.0.0.1:\(NodeEngine.PORT)")
                    return
                }
                Thread.sleep(forTimeInterval: 0.5)
            }
            self.log("engine not listening after 30s")
        }
        mon.name = "dm-health"
        mon.start()

        log("starting node main=\(project.appendingPathComponent("main.js").path)")
        // node 线程：大栈
        let t = Thread { [project] in
            let mainJs = project.appendingPathComponent("main.js").path
            let args = ["node", "--max-old-space-size=256", mainJs]
            var cargs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
            cargs.append(nil)
            let rc = node_start(Int32(args.count), &cargs)
            for p in cargs { if let p = p { free(p) } }
            self.log("node exited rc=\(rc)")
        }
        t.name = "nodejs-main"
        t.stackSize = 16 * 1024 * 1024
        t.start()
    }

    private func toast(_ text: String) {
        DispatchQueue.main.async {
            guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                  let win = scene.windows.first else { return }
            let v = UILabel()
            v.text = "  \(text)  "
            v.font = .systemFont(ofSize: 13)
            v.textColor = .black
            v.backgroundColor = UIColor(white: 1, alpha: 0.92)
            v.layer.cornerRadius = 18
            v.layer.masksToBounds = true
            v.sizeToFit()
            v.frame = CGRect(x: (win.bounds.width - v.frame.width) / 2, y: win.bounds.height - 160, width: v.frame.width, height: 36)
            v.textAlignment = .center
            v.frame.size.height = 36
            win.addSubview(v)
            UIView.animate(withDuration: 0.3, delay: 2.2, options: [], animations: { v.alpha = 0 }) { _ in v.removeFromSuperview() }
        }
    }

    private var logURL: URL {
        NodeEngine.docsDir().appendingPathComponent("node-bridge.log")
    }

    private func log(_ msg: String) {
        let line = "\(Int(Date().timeIntervalSince1970)) \(msg)\n"
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile()
            h.write(line.data(using: .utf8) ?? Data())
            try? h.close()
        } else {
            try? line.write(to: logURL, atomically: true, encoding: .utf8)
        }
    }
}

/// 小包装：用 SSZipArchive 解压
enum SSZipArchiveCompat {
    static func unzip(_ zip: URL, to dir: URL) -> Bool {
        SSZipArchive.unzipFile(atPath: zip.path, toDestination: dir.path)
    }
}
