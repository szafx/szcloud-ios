import Foundation
import SwiftUI

/// 网盘文件（对应安卓 BFile）
struct BFile: Identifiable, Hashable {
    var name: String = ""
    var path: String = ""
    var isDir: Bool = false
    var size: Int64 = 0
    var mtime: Int64 = 0
    var fsId: Int64 = 0

    var id: String { path }
}

/// 下载任务（对应安卓 Task/TaskManager 数据结构）
final class BFTask: Identifiable {
    var slowRoute = false   // 1.2.22: 当前处于慢速链（csl≠0/普通通道）→ 慢任务让路调度
    var yielded = false     // 1.2.23: 慢速让路挂起（非用户暂停；快任务跑完自动恢复）
    var slowSince: TimeInterval = 0   // 1.2.23: 速度慢判定（watchdog）起算时间
    static let QUEUED = "queued"
    static let PREPARING = "preparing"
    static let DOWNLOADING = "downloading"
    static let PAUSED = "paused"
    static let DONE = "done"
    static let FAILED = "failed"
    static let CANCELED = "canceled"

    let id: String
    let path: String
    let name: String
    var saveName: String
    let fsId: Int64
    var size: Int64
    var done: Int64 = 0
    var status: String = QUEUED
    var error: String = ""
    var archiveKind: String? = nil
    var route: String = ""
    var note: String = ""
    var doneAt: Int64 = 0
    var speed: Int64 = 0
    // 1.2.24: 本次 runTask 开始时的 (时间, 已完成字节) → ETA 用实时平均速度算
    var runStartAt: TimeInterval = 0
    var runStartDone: Int64 = 0

    // 控制标志（内存）
    var queued: Bool = false
    var pauseRequested: Bool = false
    var cancelRequested: Bool = false
    var removed: Bool = false

    init(id: String, path: String, name: String, size: Int64, fsId: Int64) {
        self.id = id
        self.path = path
        self.name = name
        self.saveName = ""
        self.size = size
        self.fsId = fsId
    }

    var displayName: String {
        saveName.isEmpty ? name : saveName
    }
}

/// 与安卓 FileAdapter 的 size 格式一致：58.86KB / 219.96MB / 2.68GB / 1.2GB
enum Fmt {
    static func sizeB(_ n: Int64) -> String {
        if n <= 0 { return "0KB" }
        if n < 1024 { return "\(n)B" }
        if n < 1048576 { return String(format: "%.2fKB", Double(n) / 1024.0) }
        if n < 1073741824 { return String(format: "%.2fMB", Double(n) / 1048576.0) }
        return String(format: "%.2fGB", Double(n) / 1073741824.0)
    }

    static func humanSize(_ n: Int64) -> String {
        if n < 1024 { return "\(n) B" }
        if n < 1048576 { return String(format: "%.1f KB", Double(n) / 1024.0) }
        if n < 1073741824 { return String(format: "%.2f MB", Double(n) / 1048576.0) }
        return String(format: "%.2f GB", Double(n) / 1073741824.0)
    }

    static func dateTime(_ ts: Int64) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    static func dateTimeSec(_ ts: Int64) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    static func dateDay(_ ts: Int64) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    static func countdown(_ ms: Int64) -> String {
        let s = max(0, ms / 1000)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

/// 文件图标映射（对应安卓 FileAdapter.iconFor / gridIconFor）
enum FileIcons {
    static func listIcon(_ f: BFile) -> String {
        f.isDir ? "ic_ft_folder" : listIcon(name: f.name)
    }

    static func listIcon(name: String) -> String {
        let ext = extOf(name)
        switch ext {
        case "zip", "rar", "7z", "tar", "gz", "bz2", "xz": return "ic_ft_archive"
        case "mp4", "mkv", "avi", "ts", "mov", "flv", "wmv", "m4v", "rmvb", "mpg", "mpeg", "webm": return "ic_ft_video"
        case "jpg", "jpeg", "png", "gif", "bmp", "webp", "heic": return "ic_ft_image"
        case "txt", "md", "log", "json", "xml", "csv": return "ic_ft_txt"
        case "exe", "msi", "bat", "cmd": return "ic_ft_exe"
        case "apk": return "ic_ft_apk"
        case "mp3", "flac", "wav", "aac", "ogg", "m4a", "ape": return "ic_ft_music"
        case "pdf": return "ic_ft_pdf"
        case "doc", "docx": return "ic_ft_word"
        case "ppt", "pptx": return "ic_ft_ppt"
        case "xls", "xlsx", "numbers": return "ic_ft_xls"
        case "html", "htm": return "ic_ft_html"
        case "epub", "mobi": return "ic_ft_epub"
        case "torrent": return "ic_ft_bt"
        case "psd": return "ic_ft_psd"
        default: return "ic_ft_other"
        }
    }

    static func gridIcon(_ f: BFile) -> String {
        if f.isDir { return "ic_ft_folder" }
        let ext = extOf(f.name)
        switch ext {
        case "zip", "rar", "7z", "tar", "gz": return "ic_grid_zip"
        case "mp4", "mkv", "avi", "ts", "mov", "flv", "wmv", "m4v", "rmvb", "mpg", "mpeg", "webm": return "ic_grid_video"
        case "jpg", "jpeg", "png", "gif", "bmp", "webp", "heic": return "ic_grid_image"
        case "txt", "md", "log", "json", "xml", "csv": return "ic_grid_txt"
        case "apk": return "ic_grid_apk"
        case "mp3", "flac", "wav", "aac", "ogg", "m4a": return "ic_grid_music"
        case "pdf": return "ic_grid_pdf"
        case "doc", "docx": return "ic_grid_doc"
        case "ppt", "pptx": return "ic_grid_ppt"
        case "xls", "xlsx": return "ic_grid_xls"
        default: return "ic_grid_other"
        }
    }

    static func extOf(_ name: String) -> String {
        let n = name.lowercased()
        guard let i = n.lastIndex(of: ".") else { return "" }
        return String(n[n.index(after: i)...])
    }
}
