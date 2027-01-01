#if DEBUG
import Foundation

extension SelfTest {
    /// Never asks GitHub: the answers are made here.
    static func checkUpdates() async {
        check("updates: a tag is read with and without v", Updates.version("v0.2.0") == "0.2.0" && Updates.version("1.10.3") == "1.10.3")
        check("updates: a tag of another form is not",
              ["", "v1.2", "v1.2.3-beta", "latest", "v1.2.3\n", "v1..3"].allSatisfy { Updates.version($0) == nil })
        check("updates: versions compare as numbers", Updates.isNewer("0.10.0", than: "0.9.0") && Updates.isNewer("1.0.0", than: "0.99.9")
              && !Updates.isNewer("0.2.0", than: "0.2.0") && !Updates.isNewer("0.1.9", than: "0.2.0"))

        let store = LocalSettings.store
        func forget() { ["checksForUpdates", "lastUpdateCheck", "toldAboutVersion"].forEach(store.removeObject) }
        forget()
        defer { forget() }
        var calls = 0
        var tag = "v0.2.0"
        var failure: (any Error)?
        let updates = Updates(installed: "0.2.0") {
            calls += 1
            if let failure { throw failure }
            return tag
        }
        let day = 86_400.0, start = Date.now

        await updates.checkIfDue(now: start)
        check("updates: the newest version says nothing by itself", calls == 1 && updates.answer == nil)
        await updates.checkIfDue(now: start + day - 1)
        check("updates: once a day", calls == 1)
        tag = "v0.3.0"
        await updates.checkIfDue(now: start + day)
        check("updates: a newer one is told", calls == 2 && updates.answer == .newer("0.3.0"))
        updates.answer = nil
        await updates.checkIfDue(now: start + 2 * day)
        check("updates: and told once", calls == 3 && updates.answer == nil)
        await updates.check(isAsked: true, now: start + 2 * day)
        check("updates: the menu tells it again", updates.answer == .newer("0.3.0"))
        updates.answer = nil

        failure = URLError(.notConnectedToInternet)
        await updates.checkIfDue(now: start + 3 * day)
        await updates.checkIfDue(now: start + 3 * day + 1)
        check("updates: no network is silent, and tried again soon", calls == 6 && updates.answer == nil)
        await updates.check(isAsked: true, now: start + 3 * day)
        check("updates: the menu says that it failed", updates.answer == .failed)
        updates.answer = nil
        (failure, tag) = (nil, "nightly")
        await updates.checkIfDue(now: start + 4 * day)
        check("updates: a strange tag is silent", updates.answer == nil)
        tag = "v0.2.0"
        await updates.check(isAsked: true, now: start + 4 * day)
        check("updates: the menu says when there is nothing newer", updates.answer == .current)
        updates.answer = nil

        store.set(false, forKey: Updates.automaticKey)
        let before = calls
        await updates.checkIfDue(now: start + 9 * day)
        check("updates: switched off, it does not ask", calls == before)
        await updates.check(isAsked: true, now: start + 9 * day)
        check("updates: switched off, the menu still does", calls == before + 1)

        store.set(true, forKey: Updates.automaticKey)
        store.set(start + 99 * day, forKey: "lastUpdateCheck")
        await updates.checkIfDue(now: start + 10 * day)
        check("updates: a last check in the future does not stop it", calls == before + 2)

        // The menu is used while the daily check is on its way.
        var answers: [CheckedContinuation<String, Never>] = []
        let slow = Updates(installed: "0.2.0") { await withCheckedContinuation { answers.append($0) } }
        let daily = Task { await slow.check(isAsked: false) }
        await wait("updates: the daily check is on its way") { answers.count == 1 }
        await slow.check(isAsked: true)
        answers.first?.resume(returning: "v0.2.0")
        await daily.value
        check("updates: one request, and the menu gets its answer", answers.count == 1 && slow.answer == .current)
    }
}
#endif
