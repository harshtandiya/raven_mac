import Foundation
import Synchronization
import Testing
@testable import RavenKit

@Suite(.serialized)
struct FilesTests {
    private static let secret = "upload-s3cr3t-value"

    private func client(_ host: String, _ handler: @escaping StubProtocol.Handler) -> RavenClient {
        StubProtocol.answer(host, handler)
        let credentials = Credentials(siteURL: URL(string: "https://\(host)")!, apiKey: "key", apiSecret: Self.secret)
        return RavenClient(credentials: credentials, session: StubProtocol.session)
    }

    private func tempFile(_ bytes: Data, ext: String = "txt") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "ravenkit-test-\(UUID().uuidString).\(ext)")
        try bytes.write(to: url)
        return url
    }

    @Test func decodesFileSizeAndBatchID() throws {
        let row = try #require(WireObject(#"""
        {"name": "m1", "channel_id": "c", "owner": "u", "creation": "t", "message_type": "File",
         "file": "/private/files/doc.pdf", "file_size": "12345", "message_batch_id": "batch-1"}
        """#))
        let msg = try #require(Message(row))
        #expect(msg.fileSize == 12345 && msg.batchID == "batch-1")

        let zeroRow = try #require(WireObject(#"""
        {"name": "m2", "channel_id": "c", "owner": "u", "creation": "t", "message_type": "Text", "file_size": 0}
        """#))
        let zero = try #require(Message(zeroRow))
        #expect(zero.fileSize == nil && zero.batchID == nil)
    }

    @Test func sanitizesAndEscapesFileNames() {
        let odd = "..  a/b\\c:d\"e\r\nf\u{00}😀 नमस्ते #1 100% " + String(repeating: "x", count: 200) + ".pdf"
        let clean = RavenClient.sanitizeUploadFileName(odd)
        #expect(clean.unicodeScalars.count <= 140)
        #expect(clean.hasSuffix(".pdf"))
        #expect(!clean.contains("\r") && !clean.contains("\n") && !clean.contains("/") && !clean.contains("\\"))
        #expect(clean.contains("😀") && clean.contains("नमस्ते") && clean.contains("#1") && clean.contains("100%"))

        let hindiLong = String(repeating: "नमस्ते", count: 40) + ".txt"
        let hindiClean = RavenClient.sanitizeUploadFileName(hindiLong)
        #expect(hindiClean.unicodeScalars.count <= 140 && hindiClean.hasSuffix(".txt"))

        let escaped = RavenClient.escapeDispositionValue("a\"b\\c\r\nd")
        #expect(escaped == #"a\"b\\cd"#)

        let chunked = RavenClient.chunkedUploadName(String(repeating: "a", count: 200) + ".bin", token: "1234abcd")
        #expect(chunked.unicodeScalars.count <= 140 && chunked.hasSuffix("-1234abcd.bin"))
        #expect(RavenClient.sanitizeUploadFileName("///\r\n..") == "file")
    }

    @Test func maxFileSizeHandlesMissingAndValues() async {
        let ok = client("maxok.test") { _ in .init(body: #"{"message": 26214400}"#) }
        #expect(await ok.maxFileSize() == 26_214_400)
        let missing = client("max417.test") { _ in .init(status: 417, body: #"{"exception": "no method"}"#) }
        #expect(await missing.maxFileSize() == nil)
        let bad = client("maxbad.test") { _ in .init(body: #"{"message": "nope"}"#) }
        #expect(await bad.maxFileSize() == nil)
    }

    @Test func uploadsSingleFileWithoutDoctypeAndCleansTemp() async throws {
        let payload = Data("hello world \r\n binary".utf8)
        let file = try tempFile(payload)
        defer { try? FileManager.default.removeItem(at: file) }

        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path())) ?? [])
        let c = client("up1.test") { _ in
            .init(body: #"{"message": {"name": "f1", "file_url": "/private/files/hi.txt", "file_name": "hi.txt", "file_size": 21}}"#)
        }
        let uploaded = try await c.uploadFile(at: file, fileName: "a\"b\r\nhi.txt")
        #expect(uploaded == UploadedFile(name: "f1", fileURL: "/private/files/hi.txt", fileName: "hi.txt", fileSize: 21))

        let seen = try #require(StubProtocol.seen("up1.test").first)
        #expect(seen.method == "POST" && seen.url == "https://up1.test/api/method/upload_file")
        #expect(seen.authorization == "token key:\(Self.secret)")
        #expect(seen.body.contains("name=\"is_private\"\r\n\r\n1"))
        #expect(seen.body.contains("name=\"total_file_size\"\r\n\r\n\(payload.count)"))
        #expect(!seen.body.contains("name=\"doctype\""))
        #expect(seen.body.contains(#"filename="a\"bhi.txt""#))
        #expect(seen.body.contains("hello world \r\n binary"))

        let after = Set((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path())) ?? [])
        let leaked = after.subtracting(before).filter { $0.hasPrefix("raven-upload-") }
        #expect(leaked.isEmpty)
    }

    @Test func chunkedUploadRestartsFromZeroOnTransientFailure() async throws {
        let payload = Data((0..<250).map { UInt8($0 & 0xFF) })
        let file = try tempFile(payload, ext: "bin")
        defer { try? FileManager.default.removeItem(at: file) }

        let attempts = Mutex<Int>(0)
        let c = client("chunk.test") { _ in
            let n = attempts.withLock { $0 += 1; return $0 }
            // Chunk 0 (1), Chunk 1 fails with 503 (2), restart Chunk 0 (3), Chunk 1 (4), Chunk 2 final (5)
            if n == 2 { return .init(status: 503, body: #"{"exception": "busy"}"#) }
            if n < 5 { return .init(body: "{}") }
            return .init(body: #"{"message": {"name": "fc", "file_url": "/private/files/data.bin", "file_name": "data.bin", "file_size": 250}}"#)
        }
        let uploaded = try await c.uploadFile(at: file, fileName: "data.bin", chunkSize: 100, retryDelays: [.milliseconds(10)])
        #expect(uploaded.name == "fc" && uploaded.fileSize == 250)

        let seen = StubProtocol.seen("chunk.test")
        #expect(seen.count == 5)
        #expect(seen[0].body.contains("name=\"chunk_index\"\r\n\r\n0"))
        #expect(seen[1].body.contains("name=\"chunk_index\"\r\n\r\n1"))
        #expect(seen[2].body.contains("name=\"chunk_index\"\r\n\r\n0"))
        #expect(seen[4].body.contains("name=\"chunk_index\"\r\n\r\n2"))
        #expect(seen[4].body.contains("name=\"chunk_byte_offset\"\r\n\r\n200"))
        #expect(seen[4].body.contains("name=\"total_chunk_count\"\r\n\r\n3"))
        // Same random upload name across every chunk and restart.
        let names = seen.compactMap { s -> String? in
            guard let r = s.body.range(of: "filename=\"") else { return nil }
            let rest = s.body[r.upperBound...]
            return rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
        }
        #expect(names.count == 5 && Set(names).count == 1 && names[0] != "data.bin")
    }

    @Test func refusesFolderMissingFileAndDoesNotRetry403Or417() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ravenkit-dir-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let c = client("err.test") { _ in
            .init(status: 417, body: #"{"_server_messages": "[\"{\\\"message\\\": \\\"File type not allowed\\\"}\"]"}"#)
        }
        await #expect(throws: RavenError.self) { try await c.uploadFile(at: dir, fileName: "folder") }
        let gone = dir.appending(path: "missing.txt")
        await #expect(throws: RavenError.self) { try await c.uploadFile(at: gone, fileName: "missing.txt") }

        let file = try tempFile(Data("x".utf8))
        defer { try? FileManager.default.removeItem(at: file) }
        let err = await #expect(throws: RavenError.self) {
            try await c.uploadFile(at: file, fileName: "bad.exe", retryDelays: [.milliseconds(1)])
        }
        #expect(err == .server(status: 417, message: "File type not allowed"))
        #expect(StubProtocol.seen("err.test").count == 1)
    }

    @Test func uploadRedirectToOtherOriginIsBlockedAndSecretRedacted() async throws {
        let file = try tempFile(Data("secret-file-content".utf8))
        defer { try? FileManager.default.removeItem(at: file) }

        let c = client("redir.test") { _ in .init(status: 307, headers: ["Location": "https://evil.test/upload"]) }
        StubProtocol.answer("evil.test") { _ in .init() }
        await #expect(throws: (any Error).self) { try await c.uploadFile(at: file, fileName: "a.txt", retryDelays: []) }
        #expect(StubProtocol.seen("evil.test").isEmpty)

        let echo = client("leak.test") { _ in
            .init(status: 403, body: #"{"exception": "a.E: token key:\#(Self.secret) forbidden"}"#)
        }
        let err = await #expect(throws: RavenError.self) { try await echo.uploadFile(at: file, fileName: "a.txt", retryDelays: []) }
        #expect(!("\(try #require(err))").contains(Self.secret))
    }

    @Test func deleteFileAndSendAttachments() async throws {
        let c = client("batch.test") { url in
            if url.path().contains("/api/resource/File/") { return .init(status: 202, body: #"{"data": "ok"}"#) }
            return .init(body: #"""
            {"message": [
              {"name": "m1", "channel_id": "c", "owner": "u", "creation": "1", "message_type": "Image", "file": "/private/files/a.png", "file_size": 100, "message_batch_id": "cid-1"},
              {"name": "m2", "channel_id": "c", "owner": "u", "creation": "2", "message_type": "Text", "text": "<p>cap</p>", "content": "cap", "message_batch_id": "cid-1"}
            ]}
            """#)
        }
        try await c.deleteFile(name: "a b/c")
        let messages = try await c.sendAttachments(
            html: "<p>cap</p>", files: [AttachmentInput(fileURL: "/private/files/a.png", fileSize: 100)],
            to: "c", clientID: "cid-1", replyingTo: "m0"
        )
        #expect(messages.count == 2 && messages[0].kind == .image && messages[0].fileSize == 100 && messages[1].batchID == "cid-1")
        let seen = StubProtocol.seen("batch.test")
        #expect(seen[0].method == "DELETE" && seen[0].url == "https://batch.test/api/resource/File/a%20b%2Fc")
        let body = try #require(WireObject(seen[1].body))
        #expect(body.string("channel_id") == "c" && body.string("client_id") == "cid-1")
        #expect(body.flag("is_reply") == true && body.string("linked_message") == "m0")
    }
}
