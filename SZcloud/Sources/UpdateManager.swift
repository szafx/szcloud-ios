import Foundation
import SwiftUI
import UIKit

/// szcloud-hub 云端工具（对齐安卓 UpdateManager 的常量与 /status /coupon 接口）+ 更新检查。
/// iOS 热更新：检查更新 → 弹窗 → 「立即更新」跳转浏览器下载新 IPA（Gitee 存档），TrollStore 点开安装。
enum UpdateManager {
    static let HUB_BASE = "https://szcloud.szafx.icu"
    static let COUPON_BIND_KEY = "szbind_c89ff7680d88722c2cffe42c21c24389"

    static var APP_VERSION_NAME: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.2.0"
    }
    static var APP_VERSION_CODE: Int {
        Int((Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0") ?? 0
    }

    static func jsonGet(_ urlStr: String) -> [String: Any]? {
        guard let url = URL(string: urlStr) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("szcloud/\(APP_VERSION_NAME)", forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var out: [String: Any]? = nil
        let task = URLSession.shared.dataTask(with: req) { data, _, _ in
            defer { sem.signal() }
            if let d = data, let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { out = j }
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 20)
        return out
    }

    static func httpPost(_ urlStr: String, _ body: String) throws -> String {
        guard let url = URL(string: urlStr) else { throw IOException("URL 非法") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("szcloud/\(APP_VERSION_NAME)", forHTTPHeaderField: "User-Agent")
        req.httpBody = body.data(using: .utf8)
        let sem = DispatchSemaphore(value: 0)
        var out = ""
        var err: Error? = nil
        let task = URLSession.shared.dataTask(with: req) { data, _, e in
            if let e = e { err = e }
            if let d = data { out = String(data: d, encoding: .utf8) ?? "" }
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 25)
        if let e = err { throw e }
        return out
    }

    /// 检查更新：拉 szcloud-hub 的 iOS manifest（/ota/ios/manifest，KV ota:ios:manifest）。
    /// 有新版本 → 弹窗 →「立即更新」跳转浏览器下载 IPA（Gitee 存档直链），下载完用 TrollStore 安装。
    static func checkUpdate(showUpToDate: Bool) {
        DispatchQueue.global().async {
            let j = jsonGet(HUB_BASE + "/ota/ios/manifest")
            let code = (j?["code"] as? NSNumber)?.intValue ?? 0
            let name = (j?["name"] as? String) ?? ""
            let desc = (j?["desc"] as? String) ?? ""
            let ipa = j?["ipa"] as? [String: Any]
            let urlStr = (ipa?["url"] as? String) ?? ""
            DispatchQueue.main.async {
                if code > APP_VERSION_CODE {
                    AppModel.shared.alert = AlertKind(
                        title: "发现新版本 v\(name)",
                        message: (desc.isEmpty ? "" : desc + "\n\n") + "点击「立即更新」用浏览器下载新 IPA，下载完在 TrollStore 中点开安装。",
                        confirm: "立即更新", cancel: "取消", onConfirm: {
                            if let u = URL(string: urlStr) { UIApplication.shared.open(u) }
                        })
                } else if showUpToDate {
                    AppModel.shared.showToast("当前已是最新版本 v\(APP_VERSION_NAME)")
                }
            }
        }
    }
}

/// 上传进度（安卓 startUpload 的 AlertDialog 进度移植）
final class UploadCenter: ObservableObject {
    static let shared = UploadCenter()
    @Published var visible = false
    @Published var message = "准备中…"
    var canceled = false
    private var running = false

    private init() {}

    func startUpload(_ urls: [URL], poly: Bool, destDir: String) {
        if running { AppModel.shared.showToast("已有上传任务在进行中"); return }
        if urls.isEmpty { return }
        running = true
        canceled = false
        DispatchQueue.main.async {
            self.visible = true
            self.message = "准备中…"
        }
        var sizes: [Int64] = []
        for u in urls {
            _ = u.startAccessingSecurityScopedResource()
            let sz = ((try? FileManager.default.attributesOfItem(atPath: u.path)[.size]) as? NSNumber)?.int64Value ?? 0
            sizes.append(sz + (poly ? Int64(UploadSource.POLY_HEAD.count) : 0))
        }
        let total = sizes.reduce(0, +)
        DispatchQueue.global().async {
            var ok = 0
            var err: String? = nil
            var done: Int64 = 0
            for (i, u) in urls.enumerated() {
                if self.canceled { break }
                let name = u.lastPathComponent
                let base = done
                let fname = UploadSource.finalName(name, poly)
                DispatchQueue.main.async { if self.visible { self.message = fname + "\n准备中…" } }
                guard let src = UploadSource.fromFile(u, polyglot: poly) else {
                    err = name + "：无法读取文件"
                    break
                }
                do {
                    _ = try BaiduApi.uploadFile(src, destDir, BaiduApi.UploadCb(onProgress: { d, _ in
                        let cur = base + d
                        let pct = total <= 0 ? 0 : Int(min(100, cur * 100 / max(1, total)))
                        DispatchQueue.main.async {
                            if self.visible {
                                self.message = fname + "\n" + Fmt.humanSize(cur) + " / " + Fmt.humanSize(total) + "（\(pct)%）"
                            }
                        }
                    }, canceled: { self.canceled }))
                    ok += 1
                    done += sizes[i]
                } catch {
                    if self.canceled { break }
                    err = name + "：" + ((error as? IOException)?.message ?? error.localizedDescription)
                    break
                }
            }
            for u in urls { u.stopAccessingSecurityScopedResource() }
            DispatchQueue.main.async {
                self.running = false
                self.visible = false
                let m = AppModel.shared
                if let e = err { m.showToast("上传失败：" + e) }
                else if ok > 0 { m.showToast("已上传 \(ok) 个文件到 \(destDir)") }
                else if self.canceled { m.showToast("已取消上传") }
                if ok > 0 {
                    if m.netSearchMode { m.runNetSearch(m.netSearchKey) }
                    else { m.loadDir(m.currentPath) }
                }
            }
        }
    }
}

/// 0.5s 心跳（安卓 startTicker 的移植）：传输页刷新 / 本地页 1.2s 自动重载 / 徽标
final class Ticker: ObservableObject {
    static let shared = Ticker()
    @Published var n = 0
    private var timer: Timer?

    private init() {
        // 放进 common 模式：手指滚动/触摸（tracking mode）时定时器也照常触发，数字不会滚着滚着定住
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.n &+= 1
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}
