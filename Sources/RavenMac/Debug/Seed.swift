#if DEBUG
import RavenKit

/// History and rows without a server, for the checks and scenes.
extension Session {
    func seed(_ messages: [Message], in id: String) {
        var window = ChannelWindow()
        _ = window.beginLoad()
        window.finishLoad(messages, hasOlder: false)
        setForChecks(window: window, in: id)
    }
}

extension PagedList {
    func seed(_ items: [Item], hasMore: Bool = false) { setForChecks(rows: items, hasMore: hasMore) }
}
#endif
