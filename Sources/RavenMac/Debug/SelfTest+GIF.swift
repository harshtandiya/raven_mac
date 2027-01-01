#if DEBUG
import AppKit
import ImageIO
import RavenKit
import SwiftUI
import UniformTypeIdentifiers

@Observable
private final class Feed {
    var items: [TranscriptItem] = []
    @ObservationIgnored var loads: [String] = []
    /// Loads wait while this is set.
    @ObservationIgnored var isHeld = false
    @ObservationIgnored var files: [String: Data] = [:]
}

private struct FeedView: View {
    let feed: Feed

    var body: some View {
        TranscriptView(
            channelID: "general", items: feed.items, users: [:], channelNames: [:], currentUserID: "me", timeZone: .gmt,
            hasOlder: false, isLoadingOlder: false, firstUnreadID: nil, threads: [:], onlineIDs: [], canCreateThread: false,
            actions: TranscriptActions(
                loadOlder: {}, didSee: { _ in }, retry: { _ in }, discard: { _ in }, reply: { _ in }, react: { _, _ in },
                openThread: { _ in }, openChannel: { _ in }, openInBrowser: { _ in },
                loadData: { path in
                    feed.loads.append(path)
                    while feed.isHeld { try await Task.sleep(for: .milliseconds(5)) }
                    guard let data = feed.files[path] else { throw URLError(.fileDoesNotExist) }
                    return data
                },
                replyInThread: { _ in }, threadAppeared: { _ in }))
    }
}

extension SelfTest {
    // MARK: Made-up files

    /// A GIF of flat colors with a white disc that moves, one frame for each time.
    static func sampleGIF(width: Int = 60, height: Int = 40, delays: [Double] = [0.1, 0.25, 0.005]) -> Data {
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, delays.count, nil) else { return Data() }
        CGImageDestinationSetProperties(file, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (index, delay) in delays.enumerated() {
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return Data() }
            let colors: [NSColor] = [.systemTeal, .systemIndigo, .systemPink]
            context.setFillColor(colors[index % 3].cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(NSColor.white.cgColor)
            let side = height / 3
            context.fillEllipse(in: CGRect(
                x: (width - side) * (index + 1) / (delays.count + 1), y: (height - side) / 2, width: side, height: side))
            CGImageDestinationAddImage(
                file, context.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
        }
        CGImageDestinationFinalize(file)
        return data as Data
    }

    /// An animated WebP made by hand, because the system only reads them: 40 x 20, red all over for 120 ms, then
    /// a blue square on it for 250, then a green one for 5. Each frame is a lossless picture of one color.
    static func sampleWebP() -> Data {
        func bytes(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        func chunk(_ name: String, _ body: [UInt8]) -> [UInt8] {
            Array(name.utf8) + bytes(body.count, 4) + body + (body.count % 2 == 1 ? [0] : [])
        }
        func picture(_ width: Int, _ height: Int, _ red: Int, _ green: Int, _ blue: Int) -> [UInt8] {
            var out: [UInt8] = [0x2F], held = 0, bits = 0
            func put(_ value: Int, _ count: Int) {
                held |= value << bits
                bits += count
                while bits >= 8 {
                    out.append(UInt8(held & 255))
                    held >>= 8
                    bits -= 8
                }
            }
            put(width - 1, 14)
            put(height - 1, 14)
            put(0, 7) // no alpha, version 0, no transform, no cache, one code group
            // Five codes of one symbol each, so the pixels themselves take no bits.
            for symbol in [green, red, blue, 255, 0] {
                put(0b101, 3)
                put(symbol, 8)
            }
            if bits > 0 { out.append(UInt8(held & 255)) }
            return out
        }
        var body = Array("WEBP".utf8)
        body += chunk("VP8X", [0x02, 0, 0, 0] + bytes(39, 3) + bytes(19, 3))
        body += chunk("ANIM", [0, 0, 0, 0, 0, 0])
        for (x, y, width, height, color, time) in [
            (0, 0, 40, 20, (255, 0, 0), 120), (10, 4, 8, 8, (0, 0, 255), 250), (20, 4, 8, 8, (0, 255, 0), 5),
        ] {
            body += chunk("ANMF", bytes(x / 2, 3) + bytes(y / 2, 3) + bytes(width - 1, 3) + bytes(height - 1, 3) + bytes(time, 3)
                + [0x02] + chunk("VP8L", picture(width, height, color.0, color.1, color.2)))
        }
        return Data(Array("RIFF".utf8) + bytes(body.count, 4) + body)
    }

    static func gifMessage(_ number: Int, _ source: String, size: String = " width=\"300\" height=\"200\"") -> TranscriptItem {
        var message = message(number)
        message.html = "<p><img data-type=\"gif\" src=\"\(source)\" alt=\"Waving\"\(size)></p>"
        message.plainText = "Sent a GIF"
        return TranscriptItem(message: message, id: message.id)
    }

    /// A transcript with GIFs for `scripts/ui.sh`. Nothing here is on the network.
    static func gifScene() -> some View {
        // Still, on their first frames, or every picture would be another one. Off screen counts as seen.
        AnimatedImage.reducesMotionForChecks = true
        AnimatedImageView.windowIsSeenForChecks = { _ in true }
        let feed = Feed()
        feed.files = [
            "https://static.klipy.com/x/wave.gif": sampleGIF(width: 300, height: 200),
            "https://static.klipy.com/x/blocks.webp": sampleWebP(),
        ]
        var text = message(1, "Ship day!")
        text.authorID = "me"
        feed.items = [
            TranscriptItem(message: text, id: text.id), gifMessage(2, "https://static.klipy.com/x/wave.gif"),
            gifMessage(3, "https://static.klipy.com/x/blocks.webp", size: " width=\"240\" height=\"120\""),
            gifMessage(4, "https://static.klipy.com/x/gone.gif", size: " width=\"200\" height=\"120\""),
        ]
        return FeedView(feed: feed)
    }

    /// Off every screen, and it takes clicks.
    private static func gifWindow(_ view: some View, width: CGFloat, height: CGFloat) -> (NSWindow, NSView) {
        let window = OffscreenWindow(
            contentRect: NSRect(x: -30000, y: -30000, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        window.orderFrontRegardless()
        lookKey(window)
        return (window, host)
    }

    private static func clickMiddle(of view: NSView) {
        guard let window = view.window else { return }
        let spot = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(mouse(.leftMouseUp), atStart: false)
        NSApp.sendEvent(mouse(.leftMouseDown))
        while let up = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) { NSApp.sendEvent(up) }
    }

    // MARK: Checks

    static func checkGIF() async {
        await checkGIFFrames()
        await checkGIFRows()
        await checkGIFInScrollView()
    }

    private static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
        guard let color = NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y) else { return [] }
        return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
    }

    private static func checkGIFFrames() async {
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }
        func times(_ clip: AnimationStore.Clip) -> [Double] { clip.keyTimes.map(\.doubleValue) }
        let gif = await AnimationStore.decode(sampleGIF(), maxPixels: 720)
        // 100 + 250 + 100: a frame that asks for 5 ms gets 100, as in a browser.
        check("gif: every frame of a GIF with its time (\(gif?.frames.count ?? 0), \(gif?.duration ?? 0) s)",
              gif?.frames.count == 3 && near(gif!.duration, 0.45)
                  && zip(times(gif!), [0, 0.1 / 0.45, 0.35 / 0.45, 1]).allSatisfy(near))
        let webp = await AnimationStore.decode(sampleWebP(), maxPixels: 720)
        check("gif: every frame of an animated WebP with its time (\(webp?.frames.count ?? 0), \(webp?.duration ?? 0) s)",
              webp?.frames.count == 3 && near(webp!.duration, 0.47)
                  && zip(times(webp!), [0, 0.12 / 0.47, 0.37 / 0.47, 1]).allSatisfy(near))
        if let frames = webp?.frames, frames.count == 3 {
            let blue = pixel(frames[2], 12, 6), green = pixel(frames[2], 22, 6), red = pixel(frames[2], 1, 1)
            check("gif: a WebP frame lies on the ones before it (\(red) \(blue) \(green))",
                  red[0] > 200 && blue[2] > 200 && green[1] > 200 && pixel(frames[0], 12, 6)[0] > 200)
        }
        let small = await AnimationStore.decode(sampleGIF(width: 400, height: 200), maxPixels: 100)
        check("gif: decoded no larger than asked", small?.frames.first?.width == 100 && small?.frames.first?.height == 50)
        let long = await AnimationStore.decode(sampleGIF(delays: Array(repeating: 0.02, count: 400)), maxPixels: 720)
        check("gif: a long one keeps fewer frames and its speed (\(long?.frames.count ?? 0), \(long?.duration ?? 0) s)",
              long.map { $0.frames.count <= 150 && near($0.duration, 8) } == true)
        let large = await AnimationStore.decode(sampleGIF(width: 1000, height: 800, delays: Array(repeating: 0.1, count: 60)), maxPixels: 1000)
        let bytes = large?.frames.reduce(0) { $0 + $1.bytesPerRow * $1.height } ?? 0
        check("gif: a large one is drawn smaller, in bounded memory (\(large?.frames.count ?? 0) frames, \(bytes >> 20) MB)",
              large?.frames.count == 60 && bytes > 0 && bytes <= AnimationStore.clipBytes * 11 / 10)
        let junk = await AnimationStore.decode(Data("not a picture".utf8), maxPixels: 720)
        check("gif: junk is no animation", junk == nil)

        let known = ["media.tenor.com", "static.klipy.com", "static1.klipy.com", "static2.klipy.com"]
        check("gif: the four GIF hosts", known.allSatisfy { MessageContent.isKnownGIFHost("https://\($0)/a.webp") })
        check("gif: and no other, and only over https", [
            "http://static.klipy.com/a.gif", "https://static3.klipy.com/a.gif", "https://klipy.com/a.gif",
            "https://static.klipy.com.example.org/a.gif", "https://example.org/static.klipy.com/a.gif",
            "https://static.klipy.com@example.org/a.gif", "/files/a.gif",
        ].allSatisfy { !MessageContent.isKnownGIFHost($0) })
        check("gif: a file is one by its ending", MessageContent.isGIFFile("/files/a.GIF?fid=1")
              && !MessageContent.isGIFFile("/files/a.gif.png"))
        var upload = message(1)
        upload.filePath = "/private/files/party.gif"
        upload.imageWidth = 300
        upload.imageHeight = 200
        check("gif: an uploaded GIF plays in its row", upload.playableGIFPath == upload.filePath)
        upload.fileSize = 30 << 20
        check("gif: a huge upload stays still", upload.playableGIFPath == nil)
    }

    private static func checkGIFRows() async {
        let feed = Feed()
        let tenor = "https://media.tenor.com/x/tenor.gif", klipy = "https://static.klipy.com/x/klipy.webp"
        let stranger = "https://example.org/x.gif", gone = "https://static.klipy.com/x/gone.gif"
        feed.files = [tenor: sampleGIF(), klipy: sampleWebP(), "/files/plain.gif": sampleGIF()]
        feed.isHeld = true
        feed.items = (1...20).map { TranscriptItem(message: message($0), id: "m\($0)") }
            + [gifMessage(21, stranger), gifMessage(22, gone), gifMessage(23, tenor), gifMessage(24, klipy)]
        var seen = true
        AnimatedImageView.windowIsSeenForChecks = { _ in seen }
        AnimatedImage.reducesMotionForChecks = false
        AnimationStore.clear()
        let (window, host) = gifWindow(FeedView(feed: feed), width: 600, height: 700)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            AnimatedImageView.windowIsSeenForChecks = nil
            AnimatedImage.reducesMotionForChecks = nil
        }
        func rest(_ milliseconds: Int = 120) async {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(milliseconds))
            host.layoutSubtreeIfNeeded()
        }
        await wait(until: { views(NSTableView.self, in: host).first != nil })
        guard window.screen == nil, let table = views(NSTableView.self, in: host).first,
              let controller = table.delegate as? TranscriptController
        else { return check("gif: a transcript off every screen", false) }
        /// The pictures of the rows that can be seen, from the top.
        func pictures() -> [AnimatedImageView] {
            views(AnimatedImageView.self, in: table).filter { !$0.visibleRect.isEmpty }
                .sorted { $0.convert($0.bounds, to: table).minY < $1.convert($1.bounds, to: table).minY }
        }
        func height(_ id: String) -> CGFloat {
            controller.rows.firstIndex { $0.item?.id == id }.map { table.rect(ofRow: $0).height } ?? 0
        }
        func click(_ picture: NSView) async {
            clickMiddle(of: picture)
            await rest(300)
        }
        let ids = ["m22", "m23", "m24"]
        await wait(until: { pictures().count == 3 })
        await rest()
        let before = ids.map(height)
        let boxes = pictures().map(\.bounds.size)
        check("gif: three pictures of a known host, none of a stranger's (\(boxes))",
              boxes.count == 3 && boxes.allSatisfy { abs($0.width - 300) < 1 && abs($0.height - 200) < 1 })
        check("gif: nothing plays before it is there", pictures().allSatisfy { !$0.isPlayingForChecks })
        feed.isHeld = false
        await wait(until: { pictures().filter(\.isPlayingForChecks).count == 2 })
        await rest()
        check("gif: a GIF and a WebP play", pictures().map(\.isPlayingForChecks) == [false, true, true])
        check("gif: the row is as high after loading, or failing, as before (\(before) \(ids.map(height)))",
              before == ids.map(height) && before.allSatisfy { $0 > 200 })
        check("gif: a stranger's picture is never asked for", !feed.loads.contains(stranger))

        // The picture that is shown changes by itself, as the render server would.
        let first = pictures()[2]
        var shown: Set<ObjectIdentifier> = []
        await wait(until: {
            if let contents = first.layer?.presentation()?.contents { shown.insert(ObjectIdentifier(contents as AnyObject)) }
            return shown.count == 3
        })
        check("gif: all three frames come by in one round (\(shown.count))", shown.count == 3)

        feed.files[gone] = sampleGIF()
        await click(pictures()[0])
        await wait(until: { pictures().first?.isPlayingForChecks == true })
        check("gif: a click on a failed one loads it again", pictures().first?.isPlayingForChecks == true)

        /// The app's own CPU time. What the render server does is not in it.
        func busy() async -> Double {
            func used() -> Double {
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                    + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
            }
            let before = used()
            try? await Task.sleep(for: .seconds(2))
            return (used() - before) / 2 * 100
        }
        await rest(500)
        let playingBusy = await busy()

        table.scrollRowToVisible(0)
        await rest()
        let all = views(AnimatedImageView.self, in: table)
        check("gif: scrolled away, nothing plays and no frames are held (\(all.count) views)",
              pictures().isEmpty && all.allSatisfy { !$0.isPlayingForChecks && !$0.hasFramesForChecks })
        table.scrollRowToVisible(controller.rows.count - 1)
        print(String(format: "time: app CPU with 3 GIFs playing %.1f%%, with them scrolled away %.1f%%", playingBusy, await busy()))
        table.scrollRowToVisible(controller.rows.count - 1)
        await wait(until: { pictures().filter(\.isPlayingForChecks).count == 3 })
        check("gif: scrolled back, they play again", pictures().filter(\.isPlayingForChecks).count == 3)

        func occlude(_ isCovered: Bool) async {
            seen = !isCovered
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
            await rest()
        }
        await occlude(true)
        check("gif: a covered or minimised window plays nothing",
              views(AnimatedImageView.self, in: table).allSatisfy { !$0.isPlayingForChecks && !$0.hasFramesForChecks })
        await occlude(false)
        check("gif: and plays again when it can be seen", pictures().filter(\.isPlayingForChecks).count == 3)
        host.isHidden = true
        check("gif: a hidden view plays nothing", views(AnimatedImageView.self, in: table).allSatisfy { !$0.isPlayingForChecks })
        host.isHidden = false

        // Reduce Motion: the first frame, until a click. The row is new, as one that scrolled back is.
        AnimatedImage.reducesMotionForChecks = true
        feed.items = Array(feed.items.prefix(20))
        await rest()
        feed.items.append(gifMessage(25, tenor))
        await wait(until: { pictures().first?.hasFramesForChecks == true })
        await rest()
        guard let still = pictures().first else { return check("gif: a picture under Reduce Motion", false) }
        check("gif: with Reduce Motion the first frame stays", still.hasFramesForChecks && !still.isPlayingForChecks
              && still.layer?.contents != nil)
        await click(still)
        check("gif: a click plays it", still.isPlayingForChecks)
        await click(still)
        check("gif: and a second one stops it", !still.isPlayingForChecks)

        AnimatedImage.reducesMotionForChecks = false
        feed.items = Array(feed.items.prefix(20))
        await rest()
        feed.items.append(gifMessage(26, "/files/plain.gif", size: ""))
        await wait(until: { pictures().first?.isPlayingForChecks == true })
        await rest()
        // 60 x 40, read from the file.
        let natural = pictures().first?.bounds.size ?? .zero
        check("gif: without a size in the message, the file's own once it is there (\(natural))",
              abs(natural.width - 60) < 1 && abs(natural.height - 40) < 1)

        var upload = message(27)
        upload.kind = .image
        upload.html = ""
        upload.filePath = "/files/upload.gif"
        upload.thumbnailPath = "/files/upload-thumb.png"
        upload.imageWidth = 300
        upload.imageHeight = 200
        feed.files["/files/upload.gif"] = sampleGIF(width: 300, height: 200)
        feed.files["/files/upload-thumb.png"] = logo()
        feed.items = Array(feed.items.prefix(20))
        await rest()
        feed.items.append(TranscriptItem(message: upload, id: upload.id))
        await wait(until: { pictures().first?.isPlayingForChecks == true })
        check("gif: an uploaded GIF plays over its thumbnail", pictures().first?.isPlayingForChecks == true
              && pictures().first.map { abs($0.bounds.width - 300) < 1 && abs($0.bounds.height - 200) < 1 } == true)

        // Every third row a GIF, and a step at a time from the end to the start.
        feed.items = (1...150).map {
            $0.isMultiple(of: 3) ? gifMessage($0, $0.isMultiple(of: 2) ? tenor : klipy) : TranscriptItem(message: message($0), id: "m\($0)")
        }
        await rest(1500)
        controller.jumpToNewestForChecks()
        await rest(300)
        guard let clip = table.enclosingScrollView?.contentView else { return }
        var steps: [Duration] = []
        var most = 0, unseen = 0
        for _ in 0..<150 {
            steps.append(ContinuousClock().measure {
                clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY - 60))
                table.enclosingScrollView?.reflectScrolledClipView(clip)
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            })
            try? await Task.sleep(for: .milliseconds(2))
            let holding = views(AnimatedImageView.self, in: table).filter(\.hasFramesForChecks)
            most = max(most, holding.count)
            unseen += holding.filter { $0.visibleRect.intersection($0.bounds).isEmpty }.count
        }
        steps.sort()
        print("time: 150 scroll steps past GIFs: median \(steps[75]), 95% under \(steps[142]), slowest \(steps[149])")
        check("gif: while scrolling, frames are held only for what is on screen (\(most) at most)", most > 0 && unseen == 0)
    }

    /// As a picker has it: SwiftUI's own scroll view, which is not a table's.
    private static func checkGIFInScrollView() async {
        AnimatedImageView.windowIsSeenForChecks = { _ in true }
        AnimatedImage.reducesMotionForChecks = false
        let data = sampleGIF()
        let window = offscreenWindow(
            ScrollView {
                LazyVStack {
                    AnimatedImage(path: "first", label: "First", maxPixels: 120, load: { _ in data }).frame(width: 120, height: 80)
                    Color.clear.frame(height: 100)
                    AnimatedImage(path: "gone", label: "", maxPixels: 120, load: { _ in throw URLError(.timedOut) })
                        .frame(width: 120, height: 80)
                    Color.clear.frame(height: 2000)
                }
            },
            width: 300, height: 300)
        defer {
            window.contentView = nil
            AnimatedImageView.windowIsSeenForChecks = nil
            AnimatedImage.reducesMotionForChecks = nil
        }
        guard let host = window.contentView else { return }
        await wait(until: { views(AnimatedImageView.self, in: host).contains { $0.isPlayingForChecks } })
        let all = views(AnimatedImageView.self, in: host)
        guard let playing = all.first(where: \.isPlayingForChecks), let scroller = playing.enclosingScrollView
        else { return check("gif: plays in a SwiftUI scroll view", false) }
        check("gif: plays in a SwiftUI scroll view, and one that failed does not",
              all.filter(\.isPlayingForChecks).count == 1 && playing.bounds.size == CGSize(width: 120, height: 80))
        func scroll(to y: CGFloat) async {
            scroller.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroller.reflectScrolledClipView(scroller.contentView)
            try? await Task.sleep(for: .milliseconds(100))
        }
        await scroll(to: 600)
        check("gif: and stops when it is scrolled away there", !playing.isPlayingForChecks && !playing.hasFramesForChecks)
        await scroll(to: 0)
        await wait(until: { views(AnimatedImageView.self, in: host).contains { $0.isPlayingForChecks } })
        check("gif: and comes back", views(AnimatedImageView.self, in: host).contains { $0.isPlayingForChecks })

        var picks = 0
        let (tile, tileHost) = gifWindow(
            Button { picks += 1 } label: {
                AnimatedImage(path: "first", label: "First", maxPixels: 120, load: { _ in data }).frame(width: 120, height: 80)
            }
            .buttonStyle(.plain),
            width: 300, height: 200)
        defer {
            tile.orderOut(nil)
            tile.contentView = nil
        }
        await wait(until: { views(AnimatedImageView.self, in: tileHost).contains { $0.isPlayingForChecks } })
        guard let picture = views(AnimatedImageView.self, in: tileHost).first else { return check("gif: a picture on a button", false) }
        clickMiddle(of: picture)
        await wait(until: { picks == 1 })
        check("gif: a button around a playing picture gets its click (\(picks))", picks == 1)
    }
}
#endif
