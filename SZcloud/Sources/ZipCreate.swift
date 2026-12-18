import Foundation
import SSZipArchive

/// 用 SSZipArchive 把目录内容压成 zip（LocalZip 用；条目名 = 各自文件名）
enum SSZipArchiveCreate {
    static func create(zip: URL, dir: URL) -> Bool {
        if FileManager.default.fileExists(atPath: zip.path) {
            try? FileManager.default.removeItem(at: zip)
        }
        return SSZipArchive.createZipFile(atPath: zip.path, withContentsOfDirectory: dir.path)
    }
}
