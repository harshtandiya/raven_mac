#if DEBUG
import Foundation

extension SelfTest {
    static func checkAvatarCache() async {
        let png = logo()
        AvatarCache.clear()
        defer { AvatarCache.clear() }

        // 20 requests at once for one path cause one load.
        do {
            let path = "/files/avatar-coalesce.png"
            var loads = 0
            var gate: CheckedContinuation<Data, Error>?
            var started: CheckedContinuation<Void, Never>?
            let tasks = (0..<20).map { _ in
                Task {
                    await AvatarCache.image(at: path) { _ in
                        loads += 1
                        return try await withCheckedThrowingContinuation { continuation in
                            gate = continuation
                            started?.resume()
                            started = nil
                        }
                    }
                }
            }
            await withCheckedContinuation { continuation in
                if gate != nil { return continuation.resume() }
                started = continuation
            }
            // Let the remaining tasks enter `running[path]` before the load finishes.
            await Task.yield()
            gate?.resume(returning: png)
            gate = nil
            var results = 0
            for task in tasks where await task.value != nil { results += 1 }
            check("avatar cache: 20 concurrent requests cause one load", loads == 1 && results == 20 && AvatarCache.cached(path) != nil)
        }

        // One caller cancelled, the others still get the picture.
        do {
            let path = "/files/avatar-cancel.png"
            var loads = 0
            var gate: CheckedContinuation<Data, Error>?
            var started: CheckedContinuation<Void, Never>?
            let loader: (String) async throws -> Data = { _ in
                loads += 1
                return try await withCheckedThrowingContinuation { continuation in
                    gate = continuation
                    started?.resume()
                    started = nil
                }
            }
            let victim = Task { await AvatarCache.image(at: path, load: loader) }
            let survivor1 = Task { await AvatarCache.image(at: path, load: loader) }
            let survivor2 = Task { await AvatarCache.image(at: path, load: loader) }
            await withCheckedContinuation { continuation in
                if gate != nil { return continuation.resume() }
                started = continuation
            }
            victim.cancel()
            await Task.yield()
            gate?.resume(returning: png)
            gate = nil
            let r1 = await survivor1.value
            let r2 = await survivor2.value
            _ = await victim.value
            check("avatar cache: cancelling one caller lets others get the picture", loads == 1 && r1 != nil && r2 != nil && AvatarCache.cached(path) != nil)
        }

        // A failure is retried (both thrown error and corrupt data).
        do {
            let path = "/files/avatar-retry.png"
            var loads = 0
            let first = await AvatarCache.image(at: path) { _ in
                loads += 1
                throw URLError(.cannotLoadFromNetwork)
            }
            let afterThrow = AvatarCache.cached(path)
            let second = await AvatarCache.image(at: path) { _ in
                loads += 1
                return Data("not-an-image".utf8)
            }
            let afterBad = AvatarCache.cached(path)
            let third = await AvatarCache.image(at: path) { _ in
                loads += 1
                return png
            }
            let fourth = await AvatarCache.image(at: path) { _ in
                loads += 1
                return png
            }
            check(
                "avatar cache: failed loads are not cached and are retried",
                first == nil && afterThrow == nil && second == nil && afterBad == nil && third != nil && fourth != nil && loads == 3
            )
        }

        // clear() cancels what runs and nothing that finishes after clear lands in the next login's cache.
        do {
            let path = "/files/avatar-clear.png"
            var loads = 0
            var oldCancelled = false
            var oldGate: CheckedContinuation<Data, Error>?
            var oldStarted: CheckedContinuation<Void, Never>?
            let oldTask = Task {
                await AvatarCache.image(at: path) { _ in
                    loads += 1
                    let data = try await withCheckedThrowingContinuation { continuation in
                        oldGate = continuation
                        oldStarted?.resume()
                        oldStarted = nil
                    }
                    oldCancelled = Task.isCancelled
                    return data
                }
            }
            await withCheckedContinuation { continuation in
                if oldGate != nil { return continuation.resume() }
                oldStarted = continuation
            }
            AvatarCache.clear()
            await Task.yield()

            var newGate: CheckedContinuation<Data, Error>?
            var newStarted: CheckedContinuation<Void, Never>?
            let newLoader: (String) async throws -> Data = { _ in
                loads += 1
                return try await withCheckedThrowingContinuation { continuation in
                    newGate = continuation
                    newStarted?.resume()
                    newStarted = nil
                }
            }
            let newTask = Task { await AvatarCache.image(at: path, load: newLoader) }
            await withCheckedContinuation { continuation in
                if newGate != nil { return continuation.resume() }
                newStarted = continuation
            }
            // Old load ignores cancellation and finishes after clear and while the next login loads the same path.
            oldGate?.resume(returning: png)
            oldGate = nil
            let oldResult = await oldTask.value
            let cachedAfterOld = AvatarCache.cached(path)

            // Coalesce with the new login's task (must not have been wiped by oldTask finishing).
            let newJoiner = Task { await AvatarCache.image(at: path, load: newLoader) }
            await Task.yield()
            newGate?.resume(returning: png)
            newGate = nil
            let newResult = await newTask.value
            let joinerResult = await newJoiner.value
            check(
                "avatar cache: clear cancels running load and blocks stale write into next login",
                oldCancelled && oldResult == nil && cachedAfterOld == nil && loads == 2 && newResult != nil && joinerResult != nil && AvatarCache.cached(path) != nil
            )
        }
    }
}
#endif
