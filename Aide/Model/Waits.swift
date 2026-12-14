import Foundation

/// How long each kind of wait in a request may take before Friday stops waiting and says so.
///
/// - `model`: one on-device model call, its tool calls included.
/// - `other`: Photos, Contacts, Reminders and network calls.
/// - `permission`: an iOS permission question. It waits on the owner reading and tapping a
///   system alert, so it gets longer than `other`; 15 seconds would fire while he is still reading.
/// - `request`: the chat's last guard on one whole request, longer than any chain of the waits
///   above, so it fires only when something with no limit of its own is stuck.
/// - `reading`: reading the text of one scan, picture or PDF page set on the phone.
/// - `backup`: one whole backup or restore - making the passphrase's key, sealing every file and
///   writing it to the folder he picked.
struct WaitLimits: Equatable, Sendable {
    var model: Duration
    var other: Duration
    var permission: Duration
    var request: Duration
    var reading: Duration = .seconds(30)
    var backup: Duration = .seconds(300)

    static let standard = WaitLimits(model: .seconds(20), other: .seconds(15), permission: .seconds(60),
                                     request: .seconds(120))
}

/// Why a wait ended without an answer.
enum WaitError: Error, Equatable, LocalizedError {
    /// The limit passed.
    case timedOut
    /// The owner tapped Cancel, or the request was stopped.
    case cancelled

    var errorDescription: String? {
        switch self {
        case .timedOut: return "it took too long"
        case .cancelled: return "it was cancelled"
        }
    }

    /// Whether `error` is a wait that ended without an answer, rather than a failure reported by
    /// what was waited on.
    static func isStop(_ error: Error) -> Bool {
        error is WaitError || error is CancellationError
    }
}

/// Where work that finished after Friday stopped waiting says what came of it - a Photos change
/// that answered late, a tool that finished after the model's limit. The chat shows each line.
final class LateNotices: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (String) -> Void)?
    private var unseen: [String] = []

    init() {}

    /// The chat listens here; lines posted before it did are handed over at once.
    func listen(_ handler: @escaping @Sendable (String) -> Void) {
        lock.lock()
        self.handler = handler
        let waiting = unseen
        unseen = []
        lock.unlock()
        waiting.forEach(handler)
    }

    func post(_ line: String) {
        lock.lock()
        guard let handler else {
            unseen.append(line)
            lock.unlock()
            return
        }
        lock.unlock()
        handler(line)
    }

    /// Lines posted with nobody listening (tests read them here).
    var posted: [String] {
        lock.lock(); defer { lock.unlock() }
        return unseen
    }
}

/// The chat's Cancel button: stops the request it was given to.
final class CancelHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var actions: [@Sendable () -> Void] = []

    init() {}

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        let run = actions
        actions = []
        lock.unlock()
        run.forEach { $0() }
    }

    fileprivate func whenCancelled(_ action: @escaping @Sendable () -> Void) {
        lock.lock()
        if cancelled {
            lock.unlock()
            action()
            return
        }
        actions.append(action)
        lock.unlock()
    }
}

/// The first of the work's result, the limit and Cancel; everything after it is ignored.
private final class FirstOutcome<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var stored: Result<T, Error>?
    private var finished = false

    /// True when this was the first outcome, the one the caller gets.
    @discardableResult
    func finish(_ outcome: Result<T, Error>) -> Bool {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return false
        }
        finished = true
        if let continuation {
            self.continuation = nil
            lock.unlock()
            continuation.resume(with: outcome)
        } else {
            stored = outcome
            lock.unlock()
        }
        return true
    }

    func attach(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        if let stored {
            self.stored = nil
            lock.unlock()
            continuation.resume(with: stored)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }
}

enum Wait {
    /// Runs `operation`, but returns as soon as it finishes, `limit` passes (`WaitError.timedOut`)
    /// or the request is cancelled (`WaitError.cancelled`), whichever comes first.
    ///
    /// The caller never waits on stuck work: the work is told to stop, but this does not wait for
    /// it to, because a call that ignores being stopped (a Photos change block whose answer never
    /// comes) would hold the screen just the same. Work that finishes after the caller stopped
    /// waiting hands its result to `late`, so the chat can say what became of it.
    static func run<T: Sendable>(within limit: Duration,
                                 cancel: CancelHandle? = nil,
                                 late: (@Sendable (Result<T, Error>) -> Void)? = nil,
                                 _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let first = FirstOutcome<T>()
        let work = Task {
            let outcome: Result<T, Error>
            do {
                outcome = .success(try await operation())
            } catch {
                outcome = .failure(error)
            }
            if !first.finish(outcome) {
                late?(outcome)
            }
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled else { return }
            if first.finish(.failure(WaitError.timedOut)) {
                work.cancel()
            }
        }
        defer { timer.cancel() }
        cancel?.whenCancelled {
            if first.finish(.failure(WaitError.cancelled)) {
                work.cancel()
            }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                first.attach(continuation)
            }
        } onCancel: {
            if first.finish(.failure(WaitError.cancelled)) {
                work.cancel()
            }
        }
    }
}
