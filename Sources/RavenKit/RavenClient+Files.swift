import Foundation
import UniformTypeIdentifiers

public struct UploadedFile: Sendable, Hashable {
    public var name: String
    public var fileURL: String
    public var fileName: String
    public var fileSize: Int

    public init(name: String, fileURL: String, fileName: String, fileSize: Int) {
        self.name = name
        self.fileURL = fileURL
        self.fileName = fileName
        self.fileSize = fileSize
    }
}

public struct AttachmentInput: Sendable, Hashable {
    public var fileURL: String
    public var fileSize: Int
    /// Makes the message a voice note.
    public var voice: VoiceNote?

    public init(fileURL: String, fileSize: Int, voice: VoiceNote? = nil) {
        self.fileURL = fileURL
        self.fileSize = fileSize
        self.voice = voice
    }

    var body: [String: Any] {
        var body: [String: Any] = ["file_url": fileURL, "file_size": fileSize]
        if let voice {
            body["voice"] = ["duration": voice.duration, "waveform": voice.waveform.map { Int($0.rounded()) }]
        }
        return body
    }
}

extension UploadedFile {
    init?(_ row: WireObject) {
        guard let name = row.string("name"), let fileURL = row.string("file_url") else { return nil }
        self.init(
            name: name, fileURL: fileURL,
            fileName: row.string("file_name") ?? name,
            fileSize: row.bytes("file_size") ?? 0
        )
    }
}

extension RavenClient {
    /// Files larger than this go in chunks so each request stays under proxy body limits.
    public static let fileChunkSize = 20 * 1024 * 1024

    /// Matches Raven's `IMAGE_EXTENSIONS` so local previews and server message types agree.
    public static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "svg", "bmp", "ico", "heic", "heif",
    ]

    public static func isImageFile(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return !ext.isEmpty && imageExtensions.contains(ext)
    }

    /// Cleans a file name for multipart upload and keeps it within Frappe's 140-code-point limit.
    public static func sanitizeUploadFileName(_ name: String, maxLength: Int = 140) -> String {
        let cleaned = String(name.unicodeScalars.filter {
            !"/:\\".unicodeScalars.contains($0) && $0.properties.generalCategory != .control
                && $0.value != 0x0D && $0.value != 0x0A
        }.map(Character.init)).drop { $0 == "." || $0 == " " }
        let base = cleaned.isEmpty ? "file" : String(cleaned)
        guard base.unicodeScalars.count > maxLength else { return base }
        if let dot = base.lastIndex(of: "."), dot > base.startIndex {
            let ext = String(base[dot...])
            let extScalars = ext.unicodeScalars.count
            if extScalars < maxLength - 1 && extScalars <= 16 {
                return prefixCharacters(String(base[..<dot]), maxScalars: maxLength - extScalars) + ext
            }
        }
        return prefixCharacters(base, maxScalars: maxLength)
    }

    /// Takes leading whole grapheme clusters without exceeding `maxScalars` Unicode code points.
    private static func prefixCharacters(_ text: String, maxScalars: Int) -> String {
        var result = ""
        var used = 0
        for character in text {
            let count = character.unicodeScalars.count
            if used + count > maxScalars { break }
            result.append(character)
            used += count
        }
        return result
    }

    /// Frappe writes chunks into a temp file named after the file. A random token keeps concurrent uploads apart.
    public static func chunkedUploadName(_ fileName: String, token: String = String(UUID().uuidString.prefix(8).lowercased())) -> String {
        let clean = sanitizeUploadFileName(fileName, maxLength: max(1, 140 - token.count - 1))
        if let dot = clean.lastIndex(of: "."), dot > clean.startIndex {
            return "\(clean[..<dot])-\(token)\(clean[dot...])"
        }
        return "\(clean)-\(token)"
    }

    /// Escapes a file name for a `Content-Disposition` quoted parameter. CR and LF never get through.
    static func escapeDispositionValue(_ value: String) -> String {
        value.unicodeScalars.filter {
            $0.value != 0x0D && $0.value != 0x0A && $0.properties.generalCategory != .control
        }.map { scalar -> String in
            switch scalar {
            case "\\": "\\\\"
            case "\"": "\\\""
            default: String(scalar)
            }
        }.joined()
    }

    /// Maximum upload size in bytes reported by Frappe, or nil when the method is missing on older servers.
    public func maxFileSize() async -> Int? {
        guard let reply = try? await http.post("frappe.core.api.file.get_max_file_size", [:]) else { return nil }
        if let size = reply as? Int, size > 0 { return size }
        if let number = reply as? NSNumber, number.intValue > 0 { return number.intValue }
        if let text = reply as? String, let size = Int(text), size > 0 { return size }
        return nil
    }

    /// Uploads a local file to `/api/method/upload_file` without `doctype`. Files larger than `chunkSize`
    /// upload in chunks and restart from chunk 0 on transient failures. Never keeps the whole file in memory.
    public func uploadFile(
        at sourceURL: URL, fileName: String, fileSize: Int64? = nil,
        chunkSize: Int = fileChunkSize,
        retryDelays: [Duration] = [.seconds(1), .seconds(3)],
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> UploadedFile {
        try Task.checkCancellation()
        let size = try Self.regularFileSize(at: sourceURL, known: fileSize)
        let effectiveChunk = max(1, chunkSize)
        let count = max(1, Int((size + Int64(effectiveChunk) - 1) / Int64(effectiveChunk)))
        let uploadName = count > 1 ? Self.chunkedUploadName(fileName) : Self.sanitizeUploadFileName(fileName)
        let mimeType = Self.mimeType(for: uploadName)

        for attempt in 0...retryDelays.count {
            do {
                return try await uploadPlan(
                    sourceURL: sourceURL, uploadName: uploadName, mimeType: mimeType,
                    totalSize: size, chunkSize: Int64(effectiveChunk), chunkCount: count,
                    onProgress: onProgress
                )
            } catch {
                if attempt >= retryDelays.count || !Self.isTransientUploadError(error) || Task.isCancelled {
                    throw error
                }
                onProgress?(0)
                try await Task.sleep(for: retryDelays[attempt])
            }
        }
        throw RavenError.badResponse
    }

    private func uploadPlan(
        sourceURL: URL, uploadName: String, mimeType: String,
        totalSize: Int64, chunkSize: Int64, chunkCount: Int,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws -> UploadedFile {
        var lastReply: Any?
        for index in 0..<chunkCount {
            try Task.checkCancellation()
            let start = Int64(index) * chunkSize
            let end = min(totalSize, start + chunkSize)
            let length = max(0, end - start)
            var fields: [(String, String)] = [
                ("is_private", "1"),
                ("total_file_size", String(totalSize)),
            ]
            if chunkCount > 1 {
                fields.append(("chunk_index", String(index)))
                fields.append(("total_chunk_count", String(chunkCount)))
                fields.append(("chunk_byte_offset", String(start)))
            }
            let (bodyURL, boundary) = try Self.writeMultipartBody(
                sourceURL: sourceURL, offset: UInt64(start), length: length,
                fileName: uploadName, mimeType: mimeType, fields: fields
            )
            defer { try? FileManager.default.removeItem(at: bodyURL) }

            let reply = try await http.upload("upload_file", file: bodyURL, boundary: boundary) { chunkFraction in
                guard let onProgress else { return }
                let overall = totalSize > 0
                    ? min(1, max(0, (Double(start) + chunkFraction * Double(length)) / Double(totalSize)))
                    : 1
                onProgress(overall)
            }
            lastReply = reply
        }
        guard let uploaded = WireObject(lastReply).flatMap(UploadedFile.init) else {
            throw RavenError.badResponse
        }
        onProgress?(1)
        return uploaded
    }

    /// Best-effort removal of an uploaded File document.
    public func deleteFile(name: String) async throws {
        try await http.deleteResource("File", name: name)
    }

    /// Sends one or more already-uploaded files with optional HTML caption. Uses `clientID` for idempotency.
    public func sendAttachments(
        html: String, files: [AttachmentInput], to channelID: String,
        clientID: String, replyingTo messageID: String? = nil, silently: Bool = false
    ) async throws -> [Message] {
        var body: [String: Any] = [
            "channel_id": channelID,
            "content": html,
            "files": files.map(\.body),
            "client_id": clientID,
        ]
        if silently { body["send_silently"] = true }
        if let messageID {
            body["is_reply"] = true
            body["linked_message"] = messageID
        }
        let reply = try await http.post("raven.api.raven_message.send_message_with_attachments", body)
        guard reply is [Any] else { throw RavenError.badResponse }
        return WireObject.list(reply).compactMap { Message($0, channelID: channelID) }
    }

    /// Builds a multipart/form-data request body in a temporary file, streaming the source file in 64 KB blocks.
    static func writeMultipartBody(
        sourceURL: URL, offset: UInt64, length: Int64,
        fileName: String, mimeType: String, fields: [(String, String)]
    ) throws -> (url: URL, boundary: String) {
        let boundary = "----RavenUpload\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "raven-upload-\(UUID().uuidString).multipart")
        guard FileManager.default.createFile(atPath: tempURL.path(percentEncoded: false), contents: nil) else {
            throw RavenError.server(status: 0, message: "Couldn't prepare the file for upload.")
        }
        do {
            let output = try FileHandle(forWritingTo: tempURL)
            defer { try? output.close() }
            for (name, value) in fields {
                let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
                try output.write(contentsOf: Data(header.utf8))
            }
            let escaped = escapeDispositionValue(fileName)
            let fileHeader = "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(escaped)\"\r\nContent-Type: \(mimeType)\r\n\r\n"
            try output.write(contentsOf: Data(fileHeader.utf8))

            if length > 0 {
                let input: FileHandle
                do {
                    input = try FileHandle(forReadingFrom: sourceURL)
                } catch {
                    throw RavenError.server(status: 0, message: "The file is no longer available.")
                }
                defer { try? input.close() }
                try input.seek(toOffset: offset)
                var remaining = length
                let blockSize = 64 * 1024
                while remaining > 0 {
                    try Task.checkCancellation()
                    let toRead = Int(min(Int64(blockSize), remaining))
                    guard let chunk = try input.read(upToCount: toRead), !chunk.isEmpty else {
                        throw RavenError.server(status: 0, message: "The file changed or moved before upload finished.")
                    }
                    try output.write(contentsOf: chunk)
                    remaining -= Int64(chunk.count)
                }
            }
            try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
            return (tempURL, boundary)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    private static func regularFileSize(at url: URL, known: Int64?) throws -> Int64 {
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey])
        } catch {
            throw RavenError.server(status: 0, message: "The file is no longer available.")
        }
        if values.isDirectory == true || values.isPackage == true {
            throw RavenError.server(status: 0, message: "Folders and app bundles can't be sent.")
        }
        if let known, known >= 0 { return known }
        return Int64(max(0, values.fileSize ?? 0))
    }

    private static func mimeType(for fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext)?.preferredMIMEType else {
            return "application/octet-stream"
        }
        return type
    }

    static func isTransientUploadError(_ error: any Error) -> Bool {
        switch error as? RavenError {
        case .offline: true
        case .server(let status, _): [408, 429, 502, 503, 504].contains(status)
        default: false
        }
    }
}
