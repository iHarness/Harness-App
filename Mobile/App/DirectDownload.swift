import Foundation

// Only validators and URLs go in Keychain. Partial payloads are excluded from backups.
final class DirectDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Failure: Error { case restart, invalid }
    private struct Record: Codable {
        let url: URL
        let validator: String?
        let name: String
        let size: Int64?
    }
    private static let key = "download.v1"
    private static let part = URL.applicationSupportDirectory.appendingPathComponent("download.partial")
    private static var record: Record? {
        guard let data = try? Vault.read(key) else { return nil }
        return try? JSONDecoder().decode(Record.self,from:data)
    }
    static var pending: URL? { record?.url }
    static func clear() {
        try? FileManager.default.removeItem(at:part)
        _ = Vault.remove(key)
    }
    private let source: URL
    private let progress: @Sendable (Int64,Int64?,Double) -> Void
    private var output: FileHandle?
    private var expected: Int64?
    private var offset: Int64 = 0
    private var received: Int64 = 0
    private var start = Date()
    private var last = Date.distantPast
    private var name = "Download.ipa"
    private var failure: Error?
    private var result: CheckedContinuation<URL,Error>?
    init(_ url: URL, progress: @escaping @Sendable (Int64,Int64?,Double) -> Void) {
        source = url
        self.progress = progress
    }
    func run() async throws -> URL {
        let previous = Self.record
        if let previous, previous.url != source { throw Failure.restart }
        var request = URLRequest(url:source)
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        if let previous {
            offset = Int64((try? Self.part.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0)
            if offset > 0 {
                if previous.size == offset { return try finish(previous.name) }
                guard let validator = previous.validator else { throw Failure.restart }
                request.setValue("bytes=\(offset)-",forHTTPHeaderField:"Range")
                request.setValue(validator,forHTTPHeaderField:"If-Range")
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        let session = URLSession(configuration:config,delegate:self,delegateQueue:nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with:request)
        // Set the continuation before cancellation can reach the delegate.
        let cancellation = DownloadCancellation()
        return try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation { continuation in
                result = continuation
                cancellation.start(task)
            }
        },onCancel:{ cancellation.cancel() })
    }
    func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest, completionHandler:@escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,
                    completionHandler:@escaping (URLSession.ResponseDisposition)->Void) {
        do {
            guard let http = response as? HTTPURLResponse, http.url?.scheme == "https" else { throw Failure.invalid }
            let tag = http.value(forHTTPHeaderField:"ETag")
            let validator = tag?.hasPrefix("\"") == true ? tag : http.value(forHTTPHeaderField:"Last-Modified")
            if offset > 0 {
                if http.statusCode == 200 || http.statusCode == 416 { throw Failure.restart }
                guard http.statusCode == 206 else { throw Failure.invalid }
                guard let old = Self.record, old.validator == validator,
                      let total = DownloadPolicy.total(http.value(forHTTPHeaderField:"Content-Range"),offset:offset,previous:old.size)
                else { throw Failure.restart }
                expected = total
                name = old.name
            } else {
                guard http.statusCode == 200 else { throw Failure.invalid }
                expected = http.expectedContentLength > 0 ? http.expectedContentLength : nil
                let proposed = URL(fileURLWithPath:http.suggestedFilename ?? name).lastPathComponent
                if proposed.lowercased().hasSuffix(".ipa"), !proposed.hasPrefix("."), proposed.utf8.count < 200 { name = proposed }
                var file = Self.part
                try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
                try Data().write(to:file,options:.completeFileProtectionUntilFirstUserAuthentication)
                var options = URLResourceValues()
                options.isExcludedFromBackup = true
                try file.setResourceValues(options)
            }
            let limit: Int64 = 6 << 30
            guard (expected ?? 0) <= limit else { throw Failure.invalid }
            if let expected, let space = try Self.part.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity,
               Int64(space) < expected * 2 - offset { throw CocoaError(.fileWriteOutOfSpace) }
            try Vault.write(Self.key,JSONEncoder().encode(Record(url:source,validator:validator,name:name,size:expected)))
            output = try FileHandle(forWritingTo:Self.part)
            try output?.seek(toOffset:UInt64(offset))
            start = Date()
            completionHandler(.allow)
        } catch { failure = error; completionHandler(.cancel) }
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
        guard failure == nil, let output else { return }
        do {
            guard offset+received <= (expected ?? (6 << 30))-Int64(data.count) else { throw Failure.invalid }
            try output.write(contentsOf:data)
            received += Int64(data.count)
            if Date().timeIntervalSince(last) > 0.25 {
                last = Date()
                progress(offset+received,expected,Double(received)/max(0.1,last.timeIntervalSince(start)))
            }
        } catch { failure = error; dataTask.cancel() }
    }
    private func finish(_ filename:String) throws -> URL {
        progress(-1,nil,0)
        guard orbit_validate_ipa(Self.part.path) == 1 else { Self.clear(); throw Failure.invalid }
        let saved = try LocalFiles.save(Self.part,asName:filename)
        Self.clear()
        return saved
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        defer { result = nil }
        do {
            try output?.close()
            if let error = failure ?? error { throw error }
            guard output != nil, received > 0, expected == nil || expected == offset+received else { throw Failure.invalid }
            result?.resume(returning:try finish(name))
        } catch { result?.resume(throwing:error) }
    }
}

private final class DownloadCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var task: URLSessionTask?
    func start(_ task: URLSessionTask) {
        lock.lock()
        self.task = task
        let stop = cancelled
        lock.unlock()
        if stop { task.cancel() } else { task.resume() }
    }
    func cancel() {
        lock.lock()
        cancelled = true
        let active = task
        lock.unlock()
        active?.cancel()
    }
}
