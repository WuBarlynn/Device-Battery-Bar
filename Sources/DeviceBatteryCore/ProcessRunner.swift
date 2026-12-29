import Foundation
import Darwin

public struct ProcessResult: Equatable, Sendable {
    public var text: String
    public var exitCode: Int32
    public var timedOut: Bool
    public var leftoverPID: pid_t?

    public init(text: String, exitCode: Int32, timedOut: Bool, leftoverPID: pid_t? = nil) {
        self.text = text
        self.exitCode = exitCode
        self.timedOut = timedOut
        self.leftoverPID = leftoverPID
    }
}

public protocol ProcessRunning: Sendable {
    func run(_ args: [String], timeout: TimeInterval, cleanupGrace: TimeInterval) -> ProcessResult?
}

/// Runs a helper with a monotonic deadline that covers both pipe I/O and process exit.
public struct POSIXProcessRunner: ProcessRunning {
    public static let defaultTimeout: TimeInterval = 5
    public static let defaultCleanupGrace: TimeInterval = 1

    public init() {}

    public func run(
        _ args: [String],
        timeout: TimeInterval = defaultTimeout,
        cleanupGrace: TimeInterval = defaultCleanupGrace
    ) -> ProcessResult? {
        guard let executable = args.first else { return nil }
        return spawn(executable, Array(args.dropFirst()), timeout: timeout, cleanupGrace: cleanupGrace)
    }

    private func spawn(
        _ executable: String,
        _ arguments: [String],
        timeout: TimeInterval,
        cleanupGrace: TimeInterval
    ) -> ProcessResult? {
        guard FileManager.default.fileExists(atPath: executable) else { return nil }

        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { return nil }
        let readFD = fds[0]
        let writeFD = fds[1]
        _ = fcntl(readFD, F_SETFL, O_NONBLOCK)

        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            close(readFD); close(writeFD)
            return nil
        }
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, readFD)
        posix_spawn_file_actions_addclose(&fileActions, writeFD)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        var argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) }
        argv.append(nil)
        defer { for case let pointer? in argv { free(pointer) } }

        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, executable, &fileActions, nil, &argv, environ)
        close(writeFD)
        guard spawnResult == 0, pid > 0 else {
            close(readFD)
            return nil
        }

        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var reachedEOF = false
        var exited = false
        var status: Int32 = 0
        let started = MonotonicTime.nowNanos()
        let timeoutNanos = UInt64(max(0, timeout) * 1_000_000_000)

        func remainingMillis() -> Int32 {
            let elapsed = MonotonicTime.nowNanos() &- started
            if elapsed >= timeoutNanos { return 0 }
            let left = timeoutNanos - elapsed
            return Int32(max(1, min(left / 1_000_000, 200)))
        }

        func pollProcess() {
            if exited { return }
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid { exited = true }
        }

        readLoop: while true {
            pollProcess()
            if remainingMillis() == 0 { break }

            var descriptor = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, remainingMillis())
            if ready == 0 { continue }
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }

            let count = Darwin.read(readFD, &buffer, buffer.count)
            if count > 0 {
                collected.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                reachedEOF = true
                break readLoop
            } else if errno == EINTR || errno == EAGAIN {
                continue
            } else {
                break
            }
        }

        // EOF only means the pipe closed. The helper may still be alive.
        while !exited && remainingMillis() > 0 {
            pollProcess()
            if exited { break }
            usleep(20_000)
        }

        var timedOut = false
        if !exited {
            timedOut = true
            kill(pid, SIGKILL)
            let cleanupStart = MonotonicTime.nowNanos()
            let cleanupNanos = UInt64(max(0, cleanupGrace) * 1_000_000_000)
            while MonotonicTime.nowNanos() &- cleanupStart < cleanupNanos {
                pollProcess()
                if exited { break }
                // Drain anything already buffered so a late write is not lost.
                let count = Darwin.read(readFD, &buffer, buffer.count)
                if count > 0 {
                    collected.append(contentsOf: buffer[0..<count])
                }
                usleep(20_000)
            }
            if !exited {
                _ = waitpid(pid, &status, WNOHANG)
                pollProcess()
            }
        } else if !reachedEOF {
            // Process exited; finish draining the pipe without blocking forever.
            let drainStart = MonotonicTime.nowNanos()
            let drainNanos = UInt64(max(0, cleanupGrace) * 1_000_000_000)
            while MonotonicTime.nowNanos() &- drainStart < drainNanos {
                let count = Darwin.read(readFD, &buffer, buffer.count)
                if count > 0 {
                    collected.append(contentsOf: buffer[0..<count])
                } else if count == 0 {
                    break
                } else if errno == EAGAIN || errno == EINTR {
                    usleep(10_000)
                } else {
                    break
                }
            }
        }

        close(readFD)

        if !exited {
            _ = waitpid(pid, &status, WNOHANG)
        }

        var leftover: pid_t?
        if kill(pid, 0) == 0 {
            leftover = pid
            kill(pid, SIGKILL)
            _ = waitpid(pid, &status, 0)
        }

        let exitCode: Int32
        if exited || leftover == nil {
            exitCode = (status & 0x7f) == 0 ? (status >> 8) & 0xff : -1
        } else {
            exitCode = -1
        }
        return ProcessResult(
            text: String(data: collected, encoding: .utf8) ?? "",
            exitCode: exitCode,
            timedOut: timedOut,
            leftoverPID: leftover
        )
    }
}
