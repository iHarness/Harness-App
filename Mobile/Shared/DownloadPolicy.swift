import Foundation

enum DownloadPolicy {
    static func total(_ range:String?, offset:Int64, previous:Int64?) -> Int64? {
        guard let range, let tail = range.split(separator:"/").last,
              let size = Int64(tail), size > offset, offset > 0,
              previous == nil || previous == size,
              range == "bytes \(offset)-\(size-1)/\(size)" else { return nil }
        return size
    }
}
