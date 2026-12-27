import Foundation

/// JSON files under `~/Library/Application Support/me.limboy.gull`, written atomically.
nonisolated enum Storage {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("me.limboy.gull", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static let cachesDirectory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("me.limboy.gull", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, to name: String) {
        do {
            let data = try JSONEncoder().encode(value)
            try data.write(to: directory.appendingPathComponent(name), options: [.atomic])
        } catch {
            NSLog("Gull: failed to save \(name): \(error)")
        }
    }
}

/// Coalesces bursts of writes (scroll positions, rescans) into one save.
final class DebouncedSaver {
    private var task: Task<Void, Never>?
    /// 最近一次 schedule() 推到的截止时间；为 nil 表示没有待执行的保存。
    private var deadline: ContinuousClock.Instant?
    private let delay: Duration
    private let action: () -> Void

    init(delay: Duration = .milliseconds(300), action: @escaping () -> Void) {
        self.delay = delay
        self.action = action
    }

    func schedule() {
        // 只顺延截止时间，不重建 Task：滚动时每帧调用也只是改一个时间戳。
        deadline = ContinuousClock.now + delay
        guard task == nil else { return }
        task = Task { [weak self] in
            guard let self else { return }
            while let target = self.deadline, ContinuousClock.now < target {
                do { try await Task.sleep(until: target, clock: .continuous) } catch { return }
            }
            self.task = nil
            self.deadline = nil
            self.action()
        }
    }

    func flush() {
        guard task != nil || deadline != nil else { return }
        // 取消后休眠会抛错，上面的任务随即退出，不会在 flush 之后再写一次。
        task?.cancel()
        task = nil
        deadline = nil
        action()
    }
}
