import AppKit
import QuickLookUI
import RavenKit
import UniformTypeIdentifiers

/// The steps that put something on the screen or start another app. Checks put their own in place.
enum AttachmentScreen {
    static var showPreview: () -> Void = { QLPreviewPanel.shared().makeKeyAndOrderFront(nil) }
    static var open: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    static var share: (URL, NSView) -> Void = { url, view in
        NSSharingServicePicker(items: [url]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }
    static var chooseDestination: @MainActor (String, NSWindow?) async -> URL? = { name, window in
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.isExtensionHidden = false
        let answer = if let window { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        return answer == .OK ? panel.url : nil
    }
    static var startDrag: (NSView, NSDraggingItem, NSEvent, any NSDraggingSource) -> Void = { view, item, event, source in
        view.beginDraggingSession(with: [item], event: event, source: source)
    }
    /// A panel that comes up in an app the user has left would take the focus back.
    static var isActive: () -> Bool = { NSApp.isActive }
}

/// One sent file, where it is shown.
struct AttachmentTarget {
    let file: Attachment
    let store: AttachmentStore
    /// What the arrow keys go through: the files sent together with this one.
    let group: () -> [Attachment]
    /// Still the conversation the user is looking at.
    let isShown: () -> Bool
    /// A last command of the place that shows the file.
    var more: (title: String, symbol: String, run: () -> Void)?

    var canQuickLook: Bool { AttachmentRules.canQuickLook(file.name) }
    var canOpen: Bool { AttachmentRules.canOpen(file.name) }

    static func group(of message: Message, among messages: [Message]) -> [Attachment] {
        let together = message.batchID.map { batch in messages.filter { $0.batchID == batch } } ?? [message]
        return together.filter { $0.kind == .file || $0.kind == .image }.compactMap(Attachment.init)
            .filter { AttachmentRules.canQuickLook($0.name) }
    }

    /// What a click does. A file that may not be previewed can only be saved.
    func activate(in window: NSWindow?) {
        if canQuickLook { quickLook(in: window) } else { saveAs(in: window) }
    }

    func quickLook(in window: NSWindow?) {
        guard canQuickLook else { return }
        let request = QuickLook.shared.newRequest()
        Task {
            // The card says why when this fails.
            guard (try? await store.url(for: file)) != nil, request == QuickLook.shared.request, isShown(),
                  AttachmentScreen.isActive()
            else { return }
            var files = group()
            if !files.contains(file) { files = [file] }
            QuickLook.shared.show(
                files.map { file in
                    QuickLook.Item(title: file.name, url: store.cached(file)) { try? await store.url(for: file) }
                },
                at: files.firstIndex(of: file) ?? 0, in: window)
        }
    }

    func open() {
        guard canOpen else { return }
        Task {
            guard let url = try? await store.url(for: file), isShown() else { return }
            if !AttachmentScreen.open(url) { store.report("No app can open this file.", for: file) }
        }
    }

    func saveAs(in window: NSWindow?) {
        Task {
            guard let destination = await AttachmentScreen.chooseDestination(file.name, window) else { return }
            guard let source = try? await store.url(for: file) else { return }
            do {
                try await Self.write(source, to: destination)
            } catch {
                store.report("Not saved. \(error.localizedDescription)", for: file)
            }
        }
    }

    func share(from view: NSView) {
        Task {
            // The row may have scrolled away while the file came.
            guard let url = try? await store.url(for: file), isShown(), view.window != nil else { return }
            AttachmentScreen.share(url, view)
        }
    }

    /// Mapped, so a large file does not sit in memory. The user has agreed to replace what is there.
    @concurrent private nonisolated static func write(_ source: URL, to destination: URL) async throws {
        try Data(contentsOf: source, options: .mappedIfSafe).write(to: destination, options: .atomic)
    }

    /// Quick Look, Open, Save As…, Share…, as far as the file allows.
    func menu(for view: NSView) -> NSMenu {
        let menu = NSMenu()
        if canQuickLook { menu.addItem(MenuChoice.item("Quick Look", "eye") { [weak view] in quickLook(in: view?.window) }) }
        if canOpen { menu.addItem(MenuChoice.item("Open", "arrow.up.forward.app") { open() }) }
        menu.addItem(MenuChoice.item("Save As…", "arrow.down.to.line") { [weak view] in saveAs(in: view?.window) })
        if canQuickLook {
            menu.addItem(MenuChoice.item("Share…", "square.and.arrow.up") { [weak view] in if let view { share(from: view) } })
        }
        if let more { menu.addItem(MenuChoice.item(more.title, more.symbol, run: more.run)) }
        return menu
    }
}

/// Runs what a menu item of an attachment holds.
private final class MenuChoice: NSObject {
    static let runner = MenuChoice()

    @objc func choose(_ item: NSMenuItem) {
        (item.representedObject as? () -> Void)?()
    }

    static func item(_ title: String, _ symbol: String, run: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(choose), keyEquivalent: "")
        item.target = runner
        item.representedObject = run
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }
}

// MARK: - Quick Look

/// The system's preview panel, as Finder's Space key shows it. It finds its data through the responder chain, so
/// this goes in behind the window.
final class QuickLook: NSResponder, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLook()

    nonisolated final class Item: NSObject, QLPreviewItem {
        let title: String
        /// Set on the main thread, which is also where the panel reads it.
        nonisolated(unsafe) var url: URL?
        let fetch: (@MainActor () async -> URL?)?
        nonisolated(unsafe) var isFetching = false

        init(title: String, url: URL?, fetch: (@MainActor () async -> URL?)? = nil) {
            (self.title, self.url, self.fetch) = (title, url, fetch)
        }

        var previewItemURL: URL! { url }
        var previewItemTitle: String! { title }
    }

    private(set) var items: [Item] = []
    private(set) var index = 0
    /// The latest click. An earlier download that ends later opens nothing.
    private(set) var request = 0
    private weak var window: NSWindow?

    func newRequest() -> Int {
        request += 1
        return request
    }

    func show(_ items: [Item], at index: Int, in window: NSWindow?) {
        guard items.indices.contains(index), let window else { return }
        self.items = items
        self.index = index
        if self.window !== window || window.nextResponder !== self {
            detach()
            nextResponder = window.nextResponder
            window.nextResponder = self
            self.window = window
        }
        AttachmentScreen.showPreview()
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared() else { return }
        panel.updateController()
        if panel.dataSource === self {
            panel.reloadData()
            panel.currentPreviewItemIndex = index
        }
    }

    /// Log out.
    func close() {
        request += 1
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().dataSource === self {
            QLPreviewPanel.shared().orderOut(nil)
        }
        items = []
        detach()
    }

    private func detach() {
        if window?.nextResponder === self { window?.nextResponder = nextResponder }
        window = nil
    }

    // AppKit calls these on the main thread and declares them for no actor.
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { !items.isEmpty }
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel?.dataSource = self
            panel?.delegate = self
            panel?.currentPreviewItemIndex = index
        }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel?.dataSource = nil
            panel?.delegate = nil
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { items.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard items.indices.contains(index) else { return nil }
        let item = items[index]
        // A file that is not here yet is fetched when the panel comes to it.
        if item.url == nil, let fetch = item.fetch, !item.isFetching {
            item.isFetching = true
            Task {
                item.url = await fetch()
                item.isFetching = false
                if item.url != nil, QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().dataSource === self {
                    QLPreviewPanel.shared().reloadData()
                }
            }
        }
        return item
    }

    /// Space closes it, as it does in Finder. Esc and the arrow keys are the panel's own.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, event.charactersIgnoringModifiers == " " else { return false }
        panel.orderOut(nil)
        return true
    }
}

// MARK: - Drag out

/// A file that is downloaded when it is dropped, under its own name.
nonisolated final class FilePromise: NSObject, NSFilePromiseProviderDelegate, Sendable {
    private let name: String
    private let source: @MainActor () async throws -> URL

    private init(name: String, source: @escaping @MainActor () async throws -> URL) {
        (self.name, self.source) = (name, source)
    }

    @MainActor static func provider(for file: Attachment, in store: AttachmentStore) -> NSFilePromiseProvider {
        let promise = FilePromise(name: file.name) { try await store.url(for: file) }
        let type = AttachmentRules.type(of: file.name) ?? .data
        let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: promise)
        // The provider holds its delegate weakly.
        provider.userInfo = promise
        return provider
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { name }

    func filePromiseProvider(
        _ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping @Sendable ((any Error)?) -> Void
    ) {
        Task { @MainActor [source] in
            do {
                try await Self.copy(try await source(), to: url)
                completionHandler(nil)
            } catch {
                completionHandler(NSError(
                    domain: "Raven", code: 1, userInfo: [NSLocalizedDescriptionKey: AttachmentStore.reason(error)]))
            }
        }
    }

    /// Downloaded first, copied after: a failure leaves nothing at the drop.
    @concurrent private static func copy(_ source: URL, to url: URL) async throws {
        let manager = FileManager.default
        let wasThere = manager.fileExists(atPath: url.path(percentEncoded: false))
        do {
            try manager.copyItem(at: source, to: url)
        } catch {
            if !wasThere { try? manager.removeItem(at: url) }
            throw error
        }
    }

    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { .main }
}
