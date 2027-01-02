import AppKit
import ImageIO
import Observation
import QuickLookThumbnailing
import RavenKit

/// A file chosen, dropped or pasted into the composer, waiting to be sent with the draft.
struct StagedFile: Identifiable, Hashable {
    enum Status: Hashable {
        case uploading(progress: Double)
        case uploaded(UploadedFile)
        case failed(String)
        case tooLarge(String)
    }

    let id: UUID
    var url: URL
    var name: String
    var size: Int64
    var isImage: Bool
    var thumbnail: CGImage?
    var orientedSize: CGSize?
    var status: Status
    var isTemporaryFile: Bool
    var uploadID: UUID?
    /// Set for a recorded voice note.
    var voice: VoiceNote? = nil

    var isUploading: Bool { if case .uploading = status { true } else { false } }
    var isUploaded: Bool { if case .uploaded = status { true } else { false } }
    var isFailed: Bool {
        switch status {
        case .failed, .tooLarge: true
        default: false
        }
    }
    var uploaded: UploadedFile? { if case .uploaded(let file) = status { file } else { nil } }
    var errorText: String? {
        switch status {
        case .failed(let text), .tooLarge(let text): text
        default: nil
        }
    }
}

/// A multi-message send (files followed by optional text) sharing one `client_id`.
struct PendingBatch {
    let clientID: String
    var itemIDs: [String]
    var files: [StagedFile]
    let html: String
    let replyToID: String?
    let isSilent: Bool
    /// Server echoes that arrived before the REST response.
    var echoes: [Message] = []
    /// True once `send_message_with_attachments` has been called, so Discard must not delete server File docs.
    var wasAttempted = false
}

/// Uploads and the files they read. Nothing draws from it.
final class FileTransfers {
    var maxFileSize: Int64?
    var uploadTasks: [UUID: Task<Void, Never>] = [:]
    var scopedFiles: [UUID: URL] = [:]
    var tempFiles: [UUID: URL] = [:]
    var pendingBatches: [String: PendingBatch] = [:]
}

extension Session {
    static let localThumbnailPrefix = "raven-local-thumb:"

    static func formatFileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    static func screenshotFileName(for date: Date = .now) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "h.mm.ss a"
        return "Screenshot \(day.string(from: date)) at \(time.string(from: date)).png"
    }

    func fetchMaxFileSize() async {
        guard !isStopped, let limit = await client.maxFileSize(), !isStopped else { return }
        transfers.maxFileSize = Int64(limit)
    }

    /// For the paperclip and the drop zone. An edit changes the text of a message and nothing else.
    func takesFiles(in channelID: String) -> Bool { !mustJoin(channelID) && edits[channelID] == nil }

    /// Stages local file URLs into a conversation's draft and starts uploading them right away.
    func stageFiles(_ urls: [URL], in channelID: String) {
        guard !mustJoin(channelID), !urls.isEmpty else { return }
        for url in urls {
            stageOneFile(url, in: channelID, displayName: url.lastPathComponent, isTemporaryFile: false)
        }
    }

    /// Writes a pasted image to a temporary PNG file and stages it like a dropped file.
    func stageImage(_ image: NSImage, in channelID: String) {
        guard !mustJoin(channelID) else { return }
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:])
        else {
            show(notice: "Couldn't read the pasted image.")
            return
        }
        stageImageData(png, name: Self.screenshotFileName(), in: channelID)
    }

    func stageImageData(_ data: Data, name: String, in channelID: String) {
        guard !mustJoin(channelID) else { return }
        let safe = RavenClient.sanitizeUploadFileName(name)
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "raven-paste-\(UUID().uuidString)-\(safe)")
        do {
            try data.write(to: tempURL, options: .atomic)
        } catch {
            show(notice: "Couldn't prepare the pasted image.")
            return
        }
        let id = stageOneFile(tempURL, in: channelID, displayName: safe, isTemporaryFile: true)
        if id == nil { try? FileManager.default.removeItem(at: tempURL) }
    }

    @discardableResult
    private func stageOneFile(_ url: URL, in channelID: String, displayName: String, isTemporaryFile: Bool) -> UUID? {
        guard edits[channelID] == nil else {
            show(notice: "Files can't be added while you edit a message.")
            return nil
        }
        let didScope = isTemporaryFile ? false : url.startAccessingSecurityScopedResource()
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey])
        } catch {
            if didScope { url.stopAccessingSecurityScopedResource() }
            show(notice: "Couldn't read \"\(displayName)\". The file may have moved.")
            return nil
        }
        if values.isDirectory == true || values.isPackage == true {
            if didScope { url.stopAccessingSecurityScopedResource() }
            show(notice: "Folders and apps can't be sent.")
            return nil
        }
        let size = Int64(max(0, values.fileSize ?? 0))
        let id = UUID()
        let isImage = RavenClient.isImageFile(displayName)
        let status: StagedFile.Status
        if let limit = transfers.maxFileSize, size > limit {
            if didScope { url.stopAccessingSecurityScopedResource() }
            status = .tooLarge("Too large (max \(Self.formatFileSize(limit)))")
        } else {
            if didScope { transfers.scopedFiles[id] = url }
            if isTemporaryFile { transfers.tempFiles[id] = url }
            status = .uploading(progress: 0)
        }
        let staged = StagedFile(
            id: id, url: url, name: displayName, size: size, isImage: isImage,
            thumbnail: nil, orientedSize: nil, status: status, isTemporaryFile: isTemporaryFile, uploadID: nil
        )
        drafts[channelID, default: Draft()].files.append(staged)
        if isImage {
            Task { await loadThumbnail(for: id, url: url, in: channelID) }
        } else if case .uploading = status {
            Task { await loadDocumentThumbnail(for: id, url: url, name: displayName, in: channelID) }
        }
        if case .uploading = status {
            startUpload(fileID: id, in: channelID)
        }
        return id
    }

    private func loadThumbnail(for fileID: UUID, url: URL, in channelID: String) async {
        guard let decoded = await ImageStore.thumbnail(at: url, maxPixels: RemoteImage.pixels), !Task.isCancelled, !isStopped else { return }
        mutateFile(fileID, in: channelID) { file in
            file.thumbnail = decoded.image
            file.orientedSize = decoded.size
        }
    }

    /// The first page or frame, as Finder shows it. The card has the file's icon until then, and for good when
    /// there is none.
    private func loadDocumentThumbnail(for fileID: UUID, url: URL, name: String, in channelID: String) async {
        // Not for a type whose preview would go to the web.
        guard AttachmentRules.canQuickLook(name) else { return }
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: 28, height: 28), scale: 2, representationTypes: .thumbnail)
        guard let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request), !isStopped
        else { return }
        // Nothing happens when the file was removed in the meantime.
        mutateFile(fileID, in: channelID) { $0.thumbnail = made.cgImage }
    }

    func startUpload(fileID: UUID, in channelID: String, batchID: String? = nil) {
        guard let file = stagedFile(fileID, in: channelID, batchID: batchID) else { return }
        if case .tooLarge = file.status { return }
        transfers.uploadTasks[fileID]?.cancel()
        let uploadID = UUID()
        mutateFile(fileID, in: channelID, batchID: batchID) {
            $0.status = .uploading(progress: 0)
            $0.uploadID = uploadID
        }
        let url = file.url
        let name = file.name
        let size = file.size
        let client = self.client
        let task = Task { [weak self] in
            do {
                let uploaded = try await client.uploadFile(
                    at: url, fileName: name, fileSize: size,
                    onProgress: { [weak self] fraction in
                        Task { @MainActor [weak self] in
                            self?.updateUploadProgress(fileID: fileID, uploadID: uploadID, progress: fraction, in: channelID, batchID: batchID)
                        }
                    }
                )
                guard let self else { return }
                let stillOwned = !self.isStopped && !Task.isCancelled
                    && self.stagedFile(fileID, in: channelID, batchID: batchID)?.uploadID == uploadID
                guard stillOwned else {
                    // Unstructured: this task may already be cancelled while the server's 200 was in flight.
                    Task { try? await client.deleteFile(name: uploaded.name) }
                    return
                }
                self.finishUpload(fileID: fileID, uploadID: uploadID, uploaded: uploaded, error: nil, in: channelID, batchID: batchID)
            } catch is CancellationError {
                return
            } catch {
                guard let self, !self.isStopped, !Task.isCancelled else { return }
                self.finishUpload(fileID: fileID, uploadID: uploadID, uploaded: nil, error: error.userText, in: channelID, batchID: batchID)
            }
        }
        transfers.uploadTasks[fileID] = task
    }

    private func updateUploadProgress(fileID: UUID, uploadID: UUID, progress: Double, in channelID: String, batchID: String?) {
        guard let file = stagedFile(fileID, in: channelID, batchID: batchID), file.uploadID == uploadID, file.isUploading else { return }
        mutateFile(fileID, in: channelID, batchID: batchID) { $0.status = .uploading(progress: progress) }
    }

    private func finishUpload(
        fileID: UUID, uploadID: UUID, uploaded: UploadedFile?, error: String?, in channelID: String, batchID: String?
    ) {
        guard let file = stagedFile(fileID, in: channelID, batchID: batchID), file.uploadID == uploadID else { return }
        transfers.uploadTasks[fileID] = nil
        mutateFile(fileID, in: channelID, batchID: batchID) {
            if let uploaded {
                $0.status = .uploaded(uploaded)
            } else {
                $0.status = .failed(error ?? "Upload failed.")
            }
        }
    }

    func retryUpload(_ fileID: UUID, in channelID: String) {
        guard let file = drafts[channelID]?.files.first(where: { $0.id == fileID }),
              case .failed = file.status
        else { return }
        startUpload(fileID: fileID, in: channelID)
    }

    func removeStagedFile(_ fileID: UUID, in channelID: String) {
        transfers.uploadTasks.removeValue(forKey: fileID)?.cancel()
        releaseScopedFile(fileID)
        removeTempFile(fileID)
        guard let index = drafts[channelID]?.files.firstIndex(where: { $0.id == fileID }) else { return }
        let removed = drafts[channelID]?.files.remove(at: index)
        if let uploaded = removed?.uploaded {
            Task { try? await client.deleteFile(name: uploaded.name) }
        }
        if drafts[channelID]?.isEmpty == true && drafts[channelID]?.replyTo == nil {
            drafts[channelID] = nil
        }
    }

    /// Cancels uploads and removes local temp files / security scopes for a session shutdown.
    func cleanUpFilesOnStop() {
        transfers.uploadTasks.values.forEach { $0.cancel() }
        transfers.uploadTasks = [:]
        for url in transfers.scopedFiles.values { url.stopAccessingSecurityScopedResource() }
        transfers.scopedFiles = [:]
        for url in transfers.tempFiles.values { try? FileManager.default.removeItem(at: url) }
        transfers.tempFiles = [:]
        transfers.pendingBatches = [:]
        recorder.shut()
        VoicePlayer.shared.stop(attachments)
        attachments.clear()
        QuickLook.shared.close()
    }

    func releaseScopedFile(_ fileID: UUID) {
        transfers.scopedFiles.removeValue(forKey: fileID)?.stopAccessingSecurityScopedResource()
    }

    func removeTempFile(_ fileID: UUID) {
        if let url = transfers.tempFiles.removeValue(forKey: fileID) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func stagedFile(_ fileID: UUID, in channelID: String, batchID: String?) -> StagedFile? {
        if let batchID, let file = transfers.pendingBatches[batchID]?.files.first(where: { $0.id == fileID }) {
            return file
        }
        if let file = drafts[channelID]?.files.first(where: { $0.id == fileID }) {
            return file
        }
        // Set aside while a message is edited: the upload goes on.
        if let file = edits[channelID]?.originalDraft.files.first(where: { $0.id == fileID }) {
            return file
        }
        for batch in transfers.pendingBatches.values {
            if let file = batch.files.first(where: { $0.id == fileID }) { return file }
        }
        return nil
    }

    private func mutateFile(_ fileID: UUID, in channelID: String, batchID: String? = nil, _ change: (inout StagedFile) -> Void) {
        if let batchID, let idx = transfers.pendingBatches[batchID]?.files.firstIndex(where: { $0.id == fileID }) {
            change(&transfers.pendingBatches[batchID]!.files[idx])
            return
        }
        if let idx = drafts[channelID]?.files.firstIndex(where: { $0.id == fileID }) {
            change(&drafts[channelID]!.files[idx])
            return
        }
        if let idx = edits[channelID]?.originalDraft.files.firstIndex(where: { $0.id == fileID }) {
            change(&edits[channelID]!.originalDraft.files[idx])
            return
        }
        for key in transfers.pendingBatches.keys {
            if let idx = transfers.pendingBatches[key]?.files.firstIndex(where: { $0.id == fileID }) {
                change(&transfers.pendingBatches[key]!.files[idx])
                return
            }
        }
    }

    // MARK: Batch send

    func sendBatch(draft: Draft, in id: String, window: ChannelWindow, silently: Bool) {
        let (text, mentions) = Mention.trimming(draft.text, mentions: draft.mentions)
        // A GIF goes with the caption, as on the web.
        let html = Self.messageHTML(text, mentions: mentions, gif: draft.gif)
        let clientID = UUID().uuidString
        let now = ServerTime.string(from: .now, in: site.timeZone)
        let quote = draft.replyTo.map { Message.Quote(messageID: $0.id, authorID: $0.authorID, preview: $0.plainText) }
        var items: [TranscriptItem] = []

        for (index, file) in draft.files.enumerated() {
            let rowID = "local \(UUID().uuidString)"
            let isLast = html.isEmpty && index == draft.files.count - 1
            let localPath = "\(Self.localThumbnailPrefix)\(file.id.uuidString)"
            if file.isImage, let thumb = file.thumbnail {
                let size = file.orientedSize ?? CGSize(width: thumb.width, height: thumb.height)
                ImageStore.seed(thumb, size: size, forPath: localPath, maxPixels: RemoteImage.pixels)
            }
            let message = Message(
                id: rowID, channelID: id, authorID: me.id, kind: file.voice != nil ? .voice : file.isImage ? .image : .file,
                html: "", plainText: file.name, createdAt: now,
                filePath: localPath, fileSize: Int(clamping: file.size), batchID: clientID,
                thumbnailPath: file.isImage && file.thumbnail != nil ? localPath : nil,
                imageWidth: file.orientedSize.map { Double($0.width) },
                imageHeight: file.orientedSize.map { Double($0.height) },
                quote: isLast ? quote : nil,
                // A voice row from the start, as high as the server's.
                payload: file.voice.map(MessagePayload.voice)
            )
            items.append(TranscriptItem(message: message, state: .sending, id: rowID))
        }
        if !html.isEmpty {
            let rowID = "local \(UUID().uuidString)"
            let message = Message(
                id: rowID, channelID: id, authorID: me.id, kind: .text,
                html: html, plainText: Self.plainText(text, gif: draft.gif), createdAt: now, batchID: clientID, quote: quote
            )
            items.append(TranscriptItem(message: message, state: .sending, id: rowID))
        }

        transfers.pendingBatches[clientID] = PendingBatch(
            clientID: clientID, itemIDs: items.map(\.id), files: draft.files, html: html, replyToID: draft.replyTo?.id, isSilent: silently
        )
        for item in items {
            outbox[id, default: []].append(PendingSend(item: item, sentAfter: window.newestAt, batchID: clientID))
        }
        drafts[id] = nil
        sendNext(in: id)
    }

    func attemptBatch(_ batchID: String, in id: String) async {
        guard var batch = transfers.pendingBatches[batchID] else { return }
        // Wait for any uploads that are still running.
        for file in batch.files where file.isUploading {
            if let task = transfers.uploadTasks[file.id] {
                await task.value
            } else {
                startUpload(fileID: file.id, in: id, batchID: batchID)
                await transfers.uploadTasks[file.id]?.value
            }
        }
        guard !isStopped, let refreshed = transfers.pendingBatches[batchID] else { return }
        batch = refreshed
        if let failed = batch.files.first(where: { $0.isFailed }) {
            setBatchState(.failed(failed.errorText ?? "Upload failed."), batchID: batchID, in: id)
            return
        }
        let inputs = batch.files.compactMap { file in
            file.uploaded.map { AttachmentInput(fileURL: $0.fileURL, fileSize: $0.fileSize, voice: file.voice) }
        }
        guard inputs.count == batch.files.count else {
            setBatchState(.failed("A file didn't finish uploading."), batchID: batchID, in: id)
            return
        }
        do {
            // After the uploads, so that a failed one leaves no empty thread.
            try await makeThread(id)
            transfers.pendingBatches[batchID]?.wasAttempted = true
            let sent = try await client.sendAttachments(
                html: batch.html, files: inputs, to: id, clientID: batchID, replyingTo: batch.replyToID, silently: batch.isSilent
            )
            confirmBatch(batchID, with: sent, in: id, preserveOrder: true)
        } catch {
            guard transfers.pendingBatches[batchID] != nil else { return }
            if !failUnmade(id, error.userText) { setBatchState(.failed(error.userText), batchID: batchID, in: id) }
        }
    }

    func retryBatch(_ batchID: String, in id: String) {
        guard let batch = transfers.pendingBatches[batchID] else { return }
        for file in batch.files {
            if case .failed = file.status {
                startUpload(fileID: file.id, in: id, batchID: batchID)
            }
        }
        setBatchState(.sending, batchID: batchID, in: id)
        sendNext(in: id)
    }

    func discardBatch(_ batchID: String, in id: String) {
        outbox[id]?.removeAll { $0.batchID == batchID }
        guard let batch = transfers.pendingBatches.removeValue(forKey: batchID) else { return }
        for file in batch.files {
            transfers.uploadTasks.removeValue(forKey: file.id)?.cancel()
            releaseScopedFile(file.id)
            removeTempFile(file.id)
            // Once a send was attempted the server may have created the message even if its answer was lost.
            if !batch.wasAttempted, let uploaded = file.uploaded {
                Task { try? await client.deleteFile(name: uploaded.name) }
            }
        }
    }

    func setBatchState(_ state: TranscriptItem.SendState, batchID: String, in id: String) {
        guard var list = outbox[id] else { return }
        for index in list.indices where list[index].batchID == batchID {
            list[index].item.state = state
        }
        outbox[id] = list
    }

    func confirmBatch(_ batchID: String, with messages: [Message], in id: String, preserveOrder: Bool = false) {
        guard let batch = transfers.pendingBatches.removeValue(forKey: batchID) else {
            for message in messages { confirm(message.id, as: message, in: id) }
            return
        }
        let ordered = preserveOrder ? messages : messages.sorted {
            let aIsText = $0.kind == .text, bIsText = $1.kind == .text
            if aIsText != bIsText { return !aIsText }
            return ($0.createdAt, $0.id) < ($1.createdAt, $1.id)
        }
        for (index, itemID) in batch.itemIDs.enumerated() {
            if index < ordered.count {
                let serverMsg = ordered[index]
                if index < batch.files.count, batch.files[index].isImage, let thumb = batch.files[index].thumbnail,
                   let path = serverMsg.thumbnailPath ?? serverMsg.filePath {
                    let size = batch.files[index].orientedSize ?? CGSize(width: thumb.width, height: thumb.height)
                    ImageStore.seed(thumb, size: size, forPath: path, maxPixels: RemoteImage.pixels)
                }
                confirm(itemID, as: serverMsg, in: id)
            } else {
                outbox[id]?.removeAll { $0.item.id == itemID }
            }
        }
        for file in batch.files {
            releaseScopedFile(file.id)
            removeTempFile(file.id)
        }
    }

    func recordBatchEcho(_ message: Message, in id: String) -> Bool {
        guard let batchID = message.batchID, var batch = transfers.pendingBatches[batchID] else { return false }
        if !batch.echoes.contains(where: { $0.id == message.id }) {
            batch.echoes.append(message)
            transfers.pendingBatches[batchID] = batch
        }
        if batch.echoes.count >= batch.itemIDs.count {
            confirmBatch(batchID, with: batch.echoes, in: id)
        }
        return true
    }
}
