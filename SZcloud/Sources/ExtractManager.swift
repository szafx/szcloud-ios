import Foundation
import SwiftUI

/// 解压任务管理器 + SwiftUI 驱动（安卓 ExtractManager/ExtractFlow 的移植）：
/// - 递归解压：压缩包套压缩包一路解到底（内层解完即删，外层保留）
/// - 加密压缩包 → 密码请求（错了提示重输），取消则中止
/// - 完成后：前台 → 弹「是否打开」/ 直接跳本地 tab；后台 → 本地通知
final class ExtractManager: ObservableObject {
    static let shared = ExtractManager()

    static let STATE_RUNNING = 0
    static let STATE_DONE = 1
    static let STATE_FAILED = 2
    static let STATE_CANCELED = 3

    final class Job {
        let src: URL
        let outDir: URL
        var state = STATE_RUNNING
        var done = 0
        var total = -1
        var bytesDone: Int64 = 0
        var bytesTotal: Int64 = -1
        var current = ""
        var archive = ""
        var count = 0
        var error = ""
        var cancelRequested = false
        var pwWrong = false
        var pwAnswer: String? = nil
        var outDirExisted = true
        let pwCond = NSCondition()

        init(src: URL, outDir: URL) {
            self.src = src
            self.outDir = outDir
        }
    }

    struct PWPrompt: Identifiable {
        let id = UUID()
        let archiveName: String
        let outName: String
        let wrong: Bool
    }

    struct FinishInfo: Identifiable {
        let id = UUID()
        let state: Int
        let count: Int
        let srcName: String
        let outDir: URL
        let error: String
    }

    // SwiftUI 观察的状态
    @Published var visible = false
    @Published var title = ""
    @Published var pct: Int? = nil          // nil=不确定
    @Published var countText = ""
    @Published var fileText = ""
    @Published var pwPrompt: PWPrompt? = nil
    @Published var finish: FinishInfo? = nil

    private var job: Job? = nil
    var backgrounded = false

    func currentJob() -> Job? { job }
    var isBusy: Bool { job != nil }

    static func outDirFor(_ src: URL) -> URL {
        let n = src.lastPathComponent
        var stem = n
        if let i = n.lastIndex(of: "."), i != n.startIndex { stem = String(n[..<i]) }
        return src.deletingLastPathComponent().appendingPathComponent(stem)
    }

    /// 开始解压（UI 调用）。返回 false=已有任务
    func start(_ src: URL) -> Bool {
        if job != nil { return false }
        let outDir = ExtractManager.outDirFor(src)
        // 1.2.47: 目标目录本来是我们要建的（不存在）→ 取消/失败时清理空目录
        //（此前密码弹窗点「取消」会留下一个空文件夹——ArchiveUtil.extract 先 createDirectory 再试密码）
        let outDirExisted = FileManager.default.fileExists(atPath: outDir.path)
        let j = Job(src: src, outDir: outDir)
        j.outDirExisted = outDirExisted
        job = j
        backgrounded = false
        DispatchQueue.main.async {
            self.visible = true
            self.title = src.lastPathComponent
            self.pct = nil
            self.countText = ""
            self.fileText = ""
            self.finish = nil
        }
        let t = Thread { [weak self] in
            guard let self = self else { return }
            do {
                _ = try self.processArchive(j, src, outDir, isRoot: true)
                j.count = ArchiveUtil.countFiles(outDir)
                j.state = ExtractManager.STATE_DONE
            } catch {
                if j.cancelRequested {
                    j.state = ExtractManager.STATE_CANCELED
                } else {
                    j.state = ExtractManager.STATE_FAILED
                    j.error = (error as? IOException)?.message ?? error.localizedDescription
                }
            }
            // 1.2.47: 取消/失败（或解出 0 个文件）且目标目录是本次新建的 → 清掉空目录
            // （密码弹窗点「取消」不再留下空文件夹；有部分文件的半成品目录不动）
            if !j.outDirExisted && (j.state != ExtractManager.STATE_DONE || j.count == 0) {
                ExtractManager.pruneEmptyDirs(outDir)
            }
            self.job = nil
            let info = FinishInfo(state: j.state, count: j.count, srcName: src.lastPathComponent,
                                  outDir: outDir, error: j.error)
            DispatchQueue.main.async {
                self.visible = false
                self.pwPrompt = nil
                self.finish = info
                if j.state == ExtractManager.STATE_DONE && self.backgrounded {
                    self.notifyDone(j)
                }
            }
        }
        t.name = "bd-extract"
        t.start()
        return true
    }

    func cancel() {
        job?.cancelRequested = true
        // 解除密码等待
        if let j = job {
            j.pwCond.lock()
            j.pwAnswer = ""
            j.pwCond.broadcast()
            j.pwCond.unlock()
        }
    }

    func providePassword(_ pw: String?) {
        guard let j = job else { return }
        j.pwCond.lock()
        j.pwAnswer = pw ?? ""
        j.pwCond.broadcast()
        j.pwCond.unlock()
    }

    func dismissFinish() { finish = nil }
    func dismissPassword() { pwPrompt = nil }

    /// 1.2.47: 自底向上删空目录（含 root 自身）——只删空目录，有文件的目录不动
    static func pruneEmptyDirs(_ root: URL) {
        let fm = FileManager.default
        var dirs: [URL] = []
        if let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) {
            for case let u as URL in en {
                if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { dirs.append(u) }
            }
        }
        for d in dirs.sorted(by: { $0.path.count > $1.path.count }) {
            let rest = (try? fm.contentsOfDirectory(atPath: d.path)) ?? []
            if rest.isEmpty { try? fm.removeItem(at: d) }
        }
        let top = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        if top.isEmpty { try? fm.removeItem(at: root) }
    }

    // ---------- 递归解压 ----------

    private func processArchive(_ j: Job, _ archive: URL, _ outDir: URL, isRoot: Bool) throws -> Int {
        if j.cancelRequested { throw IOException("已取消") }
        j.archive = archive.lastPathComponent
        var count = try extractWithPassword(j, archive, outDir)
        if !isRoot {
            try? FileManager.default.removeItem(at: archive) // 内层压缩包解完即删
        }
        count += try processDir(j, outDir)
        return count
    }

    /// 空密码先试；疑似密码问题 → 弹密码请求 → 重试，直到成功或取消
    private func extractWithPassword(_ j: Job, _ archive: URL, _ outDir: URL) throws -> Int {
        var pw = ""
        while true {
            if j.cancelRequested { throw IOException("已取消") }
            do {
                let n = try ArchiveUtil.extract(archive, outDir, pw, progress: { done, total, name, bytesDone, bytesTotal in
                    j.archive = archive.lastPathComponent
                    if total > 0 { j.done = done; j.total = total }
                    j.current = name
                    j.bytesDone = bytesDone
                    j.bytesTotal = bytesTotal
                    self.publishProgress(j)
                }, cancel: { j.cancelRequested })
                return n
            } catch {
                if j.cancelRequested { throw IOException("已取消") }
                let m = (error as? IOException)?.message ?? ""
                if m.contains("不支持的压缩格式") || m.contains("不是有效的 zip") { throw error }
                // 疑似密码问题 → 让 UI 弹密码框
                j.pwWrong = !pw.isEmpty
                let prompt = PWPrompt(archiveName: archive.lastPathComponent,
                                      outName: ExtractManager.outDirFor(archive).lastPathComponent,
                                      wrong: j.pwWrong)
                DispatchQueue.main.async { self.pwPrompt = prompt }
                // 等答案
                j.pwCond.lock()
                while j.pwAnswer == nil {
                    if !j.pwCond.wait(until: Date().addingTimeInterval(0.2)) {
                        if j.cancelRequested { break }
                    }
                }
                let ans = j.pwAnswer ?? ""
                j.pwAnswer = nil
                j.pwCond.unlock()
                if j.cancelRequested || ans.isEmpty && j.pwWrong {
                    // 空密码且原本已经错过：视为取消
                    throw IOException("已取消")
                }
                pw = ans
                DispatchQueue.main.async { self.pwPrompt = nil }
            }
        }
    }

    private func processDir(_ j: Job, _ dir: URL) throws -> Int {
        if j.cancelRequested { throw IOException("已取消") }
        var count = 0
        let ls = ArchiveUtil.listFiles(dir).sorted { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
        for f in ls {
            if j.cancelRequested { throw IOException("已取消") }
            let isDir = (try? f.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                count += try processDir(j, f)
            } else if isArchive(f) {
                var stem = f.lastPathComponent
                if let i = stem.lastIndex(of: "."), i != stem.startIndex { stem = String(stem[..<i]) }
                let target = f.deletingLastPathComponent().appendingPathComponent(stem)
                count += try processArchive(j, f, target, isRoot: false)
            }
        }
        return count
    }

    private func isArchive(_ f: URL) -> Bool {
        if ArchiveUtil.extKind(f.lastPathComponent) != nil { return true }
        return ArchiveUtil.sniff(f) != nil
    }

    private func publishProgress(_ j: Job) {
        var pctValue: Int? = nil
        if j.bytesTotal > 0 { pctValue = Int(min(100, j.bytesDone * 100 / j.bytesTotal)) }
        else if j.total > 0 { pctValue = min(100, j.done * 100 / j.total) }
        var cnt = j.total > 0 ? "\(j.done)/\(j.total) 项" : "\(j.done) 项"
        if j.bytesTotal > 0 { cnt += "  \(Fmt.humanSize(j.bytesDone)) / \(Fmt.humanSize(j.bytesTotal))" }
        else if j.bytesDone > 0 { cnt += "  \(Fmt.humanSize(j.bytesDone))" }
        let arc = j.archive.isEmpty ? j.src.lastPathComponent : j.archive
        let cur = j.current
        DispatchQueue.main.async {
            self.title = arc
            self.pct = pctValue
            self.countText = cnt
            self.fileText = "当前：" + cur
        }
    }

    private func notifyDone(_ j: Job) {
        Notifications.post(title: "解压完成", body: "\(j.src.lastPathComponent)（\(j.count) 个文件）")
    }
}

/// 本地通知小工具
enum Notifications {
    static func post(title: String, body: String, id: String = UUID().uuidString) {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            guard s.authorizationStatus == .authorized || s.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            let req = UNNotificationRequest(identifier: id, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(req)
        }
    }

    static func requestAuth() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }
}
