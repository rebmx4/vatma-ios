import Foundation

/// Independent of URLSession so the recovery decisions can be tested without a network.
enum TransferRecovery {
    enum Action: Equatable {
        case fail
        case awaitRoute
        case retry(after: Int)
    }

    enum LegacyPublication: Equatable {
        case complete
        case retry
    }

    static func action(network: URLError.Code?, status: Int?, attempt: Int,
                       hasRoute: Bool, automatic: Bool, canRenew: Bool,
                       retryAfter: Int? = nil) -> Action {
        let connectionError = network.map {
            [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed, .dataNotAllowed].contains($0)
        } ?? false
        // Don't burn the retry budget while neither address is reachable. The
        // route monitor wakes manual jobs only after authenticating the PC.
        if connectionError && !hasRoute && !automatic { return .awaitRoute }
        let retryable = connectionError || (status == 401 && attempt == 0 && canRenew)
            || (status == 404 && automatic)
            || (status.map { [408, 412, 416, 429, 502, 503, 504].contains($0) } ?? false)
        guard retryable, (0..<6).contains(attempt) else { return .fail }
        let backoff = min(30, 1 << attempt)
        if let retryAfter, status == 429 || status == 503 {
            // Never hammer a busy server or leave a task sleeping indefinitely.
            guard retryAfter <= 3600 else { return .fail }
            return .retry(after: max(backoff, retryAfter))
        }
        return .retry(after: backoff)
    }

    static func retryAfter(_ value: String?, now: Date = Date()) -> Int? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.utf8.count <= 64 else { return nil }
        if value.utf8.allSatisfy({ (48...57).contains($0) }) { return Int(value) ?? Int.max }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'"
        guard let date = formatter.date(from: value) else { return nil }
        return max(0, Int(ceil(date.timeIntervalSince(now))))
    }

    static func eligibleForRecovery(_ job: DiskJob, retryPending: Bool) -> Bool {
        guard !retryPending, job.asset == nil, job.hiddenFromQueue != true,
              !job.isFinished, !job.isStopped else { return false }
        // Don't revive a terminal failure on every scene activation or network
        // change. Explicit Retry is still available to the owner.
        if job.downloadURL != nil { return job.canStopDownload || job.phase == "Проверка файла" }
        return [DiskJob.waiting, "Подготовка", "Выгрузка", "Проверка на ПК", "Восстанавливаю соединение",
                "Ожидание сети", "Обновление входа", "Ожидание выбранного диска", "Уточнение версии файла",
                "ПК занят. Повторю автоматически", "Ожидание службы передачи на ПК"].contains(job.phase)
    }

    static func downloadName(_ job: DiskJob) -> String {
        String(job.id.prefix(8)) + "-" + job.name
    }

    static func legacyPublication(_ job: DiskJob, in documents: URL, active: Bool) -> LegacyPublication? {
        guard !active, job.computerID == nil, job.asset == nil, job.hiddenFromQueue != true,
              job.destination == nil, job.downloadURL != nil, job.phase == "Скачивание", let name = job.localName else { return nil }
        guard name.utf8.elementsEqual(downloadName(job).utf8), !name.contains("/"), !name.contains("\\"),
              !name.utf8.contains(0) else { return .retry }
        let file = documents.appendingPathComponent(name, isDirectory: false)
        let manager = FileManager.default
        do {
            // File attributes describe the directory entry itself, including symlinks.
            let parent = try manager.attributesOfItem(atPath: documents.path)
            guard parent[.type] as? FileAttributeType == .typeDirectory else { return .retry }
            let attributes = try manager.attributesOfItem(atPath: file.path)
            return attributes[.type] as? FileAttributeType == .typeRegular ? .complete : .retry
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return .retry
        } catch {
            return nil
        }
    }

    /// A URLSession completion alone doesn't mean a file was committed.
    /// Stops and intentional handovers follow their own reconciliation path.
    static func interruptedDownload(stillRunning: Bool, handover: Bool, committed: Bool,
                                    error: URLError.Code?, hasOtherError: Bool) -> Bool {
        guard stillRunning, !handover, !committed, !hasOtherError else { return false }
        return error == nil || error == .cancelled
    }
}

/// Only report a new start for the first request, a repeated offset or a
/// route change. Normal sequential chunks must not swamp the phone journal.
struct DownloadTiming {
    private var started: TimeInterval?
    private var lastRequest: TimeInterval?
    private var lastRoute: String?
    private var lastOffset: Int64?
    private(set) var awaitingFirstByte = false

    static func elapsed(since start: TimeInterval,
                        now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Int64 {
        Int64(max(0, (now - start) * 1000).rounded())
    }

    var transferDuration: Int64? { started.map { Self.elapsed(since: $0) } }

    mutating func beginRequest(routeKey: String, offset: Int64,
                               now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        let report = lastRoute != routeKey || lastOffset.map { offset <= $0 } != false
        if started == nil { started = now }
        lastRequest = now
        lastRoute = routeKey
        lastOffset = offset
        awaitingFirstByte = report
        return report
    }

    mutating func firstByte(now: TimeInterval) -> Int64? {
        guard awaitingFirstByte, let lastRequest else { return nil }
        awaitingFirstByte = false
        return Self.elapsed(since: lastRequest, now: now)
    }
}
