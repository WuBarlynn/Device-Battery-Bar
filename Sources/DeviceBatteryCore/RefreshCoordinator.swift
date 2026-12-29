import Foundation

/// Ensures overlapping refresh callers share one in-flight round and that a
/// stopped generation cannot publish a late result.
public actor RefreshCoordinator {
    public private(set) var generation: Int = 0
    private var inFlight: Task<Int, Never>?
    public private(set) var startedRounds = 0
    public private(set) var committedRounds = 0

    public init() {}

    public func stop() {
        generation += 1
        inFlight?.cancel()
        inFlight = nil
    }

    public func restart() {
        stop()
    }

    /// Runs `work` once for the current generation. Concurrent callers wait for
    /// the same task. The returned generation is the one that owned the work.
    public func run(_ work: @escaping @Sendable () async -> Void) async -> Int {
        if let inFlight {
            return await inFlight.value
        }
        let owner = generation
        startedRounds += 1
        let task = Task<Int, Never> {
            await work()
            return owner
        }
        inFlight = task
        let finished = await task.value
        if inFlight != nil {
            inFlight = nil
        }
        if finished == generation {
            committedRounds += 1
        }
        return finished
    }

    public func shouldCommit(_ owner: Int) -> Bool {
        owner == generation
    }
}
