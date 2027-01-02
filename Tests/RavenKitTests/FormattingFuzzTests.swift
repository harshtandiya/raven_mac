import Foundation
import Testing
@testable import RavenKit

// BASELINE-GEN-BEGIN
private struct Random {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((z ^ (z >> 31)) % UInt64(bound))
    }
    mutating func pick<T>(_ list: [T]) -> T { list[next(list.count)] }
}

/// Text with mentions at known places. Each mention has its own id.
private func draft(_ random: inout Random, atoms: [String], names: [String], length: Int) -> (String, [Mention]) {
    var text = ""
    var mentions: [Mention] = []
    for _ in 0..<(1 + random.next(length)) {
        if random.next(12) == 0 {
            let name = random.pick(names)
            let isUser = random.next(3) > 0
            let token = (isUser ? "@" : "#") + name
            mentions.append(Mention(
                kind: isUser ? .user : .channel, id: "m\(mentions.count)", label: name,
                range: NSRange(location: text.utf16.count, length: token.utf16.count)))
            text += token
        } else {
            text += random.pick(atoms)
        }
    }
    return (text, mentions)
}

private let names = ["Alice", "general", "नीता", "Bo Li", "a*b*", "<x>\"y\""]

private let plainAtoms = [
    "a", "b", "word", "x", "7", "कि", "न्दी", "👩🏽‍💻", "❤️", "\u{301}", "\u{200D}", " ", " ", " ", "  ", "\n", "\r", "\r\n", "\t", ".", ", ",
    "`", "```", "\n```\n", "```swift\n", "https://a.example/x", "http://", "https://a.example/q?a=1&b=2).", "<", ">", "\"", "'", "&",
    "&lt;", "(", ")", "]", "-", "_", "1.", "#", "@", "!",
]

/// A few hundred drafts in which nothing is a marker.
private func plainSamples() -> [(String, [Mention])] {
    var random = Random(state: 6)
    var samples: [(String, [Mention])] = []
    while samples.count < 500 {
        let sample = draft(&random, atoms: plainAtoms, names: ["Alice", "general", "नीता", "Bo Li", "<x>\"y\""], length: 24)
        let isPrefixed = sample.0.split(whereSeparator: \.isNewline).contains {
            $0.hasPrefix("- ") || $0.hasPrefix("> ") || $0.drop(while: \.isNumber).hasPrefix(". ") && $0.first?.isNumber == true
        }
        if !isPrefixed { samples.append(sample) }
    }
    return samples
}

private func fnv(_ text: String) -> UInt32 {
    text.utf8.reduce(2_166_136_261) { ($0 ^ UInt32($1)) &* 16_777_619 }
}
// BASELINE-GEN-END

/// `compose` of `plainSamples()` as the commit before markers wrote it, one hash each.
private let plainBefore: [UInt32] = [
    0x81a21ba8, 0xcd4b5386, 0x394beafe, 0xd45b202b, 0xdbcf460f, 0x32768f29, 0x26cfc179, 0xafdba613, 0x30aaa125, 0x7e057c84,
    0xd0936a24, 0xfd7971a9, 0xb3708ae0, 0xfa685f52, 0x1ac4835a, 0xe9b43343, 0xe3bc282b, 0xac40e900, 0x767a3511, 0x4ff7043f,
    0x89cd7385, 0xae9ea7a, 0xfc0336b5, 0x14f0918e, 0x54289506, 0xb64e0f63, 0x6eea601a, 0xa84a873c, 0x9c6cad78, 0x4770b0ee,
    0x14d2b052, 0xd1523539, 0x635c8ca7, 0xe7294c7b, 0x5c3f7e98, 0x31ba9a8d, 0x84a7d868, 0x5b4729b8, 0xbeb556c9, 0xb8909718,
    0x9a5c7, 0xc32adc49, 0xd37699e2, 0xed426220, 0x4222473c, 0x1d75018, 0x1050a669, 0xb8fb2b3a, 0xbd4e5891, 0x707cf90b,
    0x1920e522, 0xb202e5d4, 0x19d1c5c3, 0xc75f9a07, 0x53c6c7ab, 0xda383064, 0x59361219, 0xd3ed2f38, 0x61722a96, 0xd6e4c487,
    0x7a23d5bc, 0xcfb78d65, 0x4043adef, 0xa250694e, 0xaf1be000, 0xe1cd5ba2, 0xc68df024, 0xbbde2c52, 0x24b71510, 0x9561100f,
    0x3c5a9f, 0x29e1a085, 0xa83c3b5f, 0x70ed17f, 0x6c731add, 0xd92cbfb0, 0x5bb5da04, 0x7990724c, 0x649cf1b1, 0x8193fa61,
    0x24929f3a, 0x8454ed77, 0xb81aa64f, 0xe44a632a, 0xcf8bc015, 0xb312283c, 0xe13bee2a, 0x9b7f9825, 0x11f71cdb, 0x4452e28,
    0x2c7aedb5, 0x616f14dc, 0x66d91ab2, 0x7d7963ec, 0xd883ead7, 0xf3ff76c5, 0xa0e8588f, 0x3ea153d, 0x57fb2b1e, 0x74aa53a5,
    0xe59a5f88, 0xda995619, 0xd0cd03bd, 0x358ad340, 0x76e094fc, 0x6bd72450, 0xe6eb8721, 0x7a043e83, 0xd312a655, 0xf79332c1,
    0xed4a4850, 0xb2294722, 0xa3f18c4d, 0xafeecf36, 0x5f7545d2, 0xf78144b2, 0x3bd82901, 0xabd04604, 0xeeb60dc4, 0xced2b2c8,
    0xff149328, 0x4ba90302, 0x60db3c35, 0x4b285a90, 0xa28205a3, 0xbcbb3553, 0x7d1f88a9, 0xdc0721e3, 0x28867896, 0x29e53696,
    0x8c772929, 0xe5574b9d, 0xbbea8433, 0x6d3e1d5e, 0xf503accd, 0x4e5f0aa9, 0xb3708ae0, 0xd7dccdb, 0x863791b0, 0x5b5b7bb,
    0x30e08b92, 0x808765d5, 0xca1f180f, 0xc1c81544, 0x9145184a, 0xe821b4ce, 0xa458b665, 0x721179af, 0x48d1e850, 0x7b83ac83,
    0xdf0c7062, 0xcfd5b4ae, 0x7d6bef48, 0x41ec93e6, 0xd39529b2, 0x1fbbcbbd, 0xe96e5262, 0x2b69e18, 0xe7655668, 0x9cb20625,
    0x757be2cb, 0x62f86841, 0xdce1fb79, 0xa6bdf91d, 0x44a56537, 0xe3ff9b4e, 0x2783c83b, 0x1aba8e8, 0xe3bc282b, 0x90cc0aed,
    0x17db2f60, 0xf5f13b5a, 0x3e0d5ab6, 0xf0ad227b, 0xff12b552, 0x3154c119, 0x8f212408, 0x3c2795a0, 0x7526cdda, 0x344fe8eb,
    0x742140dc, 0xb91dfd42, 0x264d5d04, 0x70b6d11b, 0x1168fc59, 0xb5d3abe2, 0x2f381110, 0xd0764fa5, 0x94351a19, 0x475ceac7,
    0x50c14177, 0xf7bedbe7, 0x90a54116, 0x264646f9, 0x87f39a4c, 0x15662541, 0xa9ee5b2a, 0x4b0cb6f8, 0x79c67266, 0xe3f19790,
    0x3c0c7741, 0x9ac7afff, 0x1d71fb80, 0x6e1908bd, 0xe2c5fd17, 0xffbcfe08, 0xd0e1c22, 0xadaa5eff, 0xac1bc175, 0xfc47ceac,
    0xc7f51b2f, 0x46314dfa, 0xda0e1e44, 0x540b3489, 0xce067cdd, 0x8ead004, 0xdefeeb17, 0xa90b0ed2, 0x8399b2a5, 0x2c16cf19,
    0xe3bc282b, 0xefcb5d86, 0xd2680dfa, 0xf0da993b, 0xf7fb7e51, 0xa0f5301c, 0xcbb53e17, 0x17afc854, 0x8c3e2207, 0x3b3f3031,
    0x25012c77, 0xfd83c937, 0x4924e060, 0xe138bdfc, 0xc02a54b6, 0xa02a46c5, 0x96e9cfde, 0x1185d043, 0x7427ca34, 0xbc98ed00,
    0x620f40a5, 0xdf05e2d6, 0x6afe872b, 0x295b7135, 0x5c42dafb, 0x93cebbc0, 0xe5fa59a9, 0x6100573f, 0xa849aa28, 0x979eb30f,
    0x1a209ad4, 0xda383064, 0x9d5c1e44, 0x5f6d76f3, 0xab84eb8, 0x16442b45, 0x659d260e, 0xfc6752f5, 0xfe87519c, 0x91495d2c,
    0xa103b06b, 0xb90c1b6e, 0x8ec6ea0a, 0xbcedcea7, 0x9ef09f9c, 0xa08b9c9b, 0xda7d49f7, 0x3764624c, 0x85a8e920, 0x6c814570,
    0x723371c2, 0x6edc43b7, 0xef8aaefd, 0x28888212, 0xcbf9b1ec, 0xb65c28e5, 0x44f09622, 0x190b6626, 0x971160da, 0x75193315,
    0x29f6dd3f, 0x1afcfc2, 0xa123d202, 0x97ef35ac, 0xbbd0ff76, 0xf1f6f38e, 0x7acb783b, 0x26fbaf26, 0xd5f555ba, 0xb2201f27,
    0x5468e165, 0x10e72d74, 0xcb5af0b4, 0x506627d9, 0xae913367, 0x93ab015c, 0x107d7c2d, 0xf6591b56, 0xe7cb955a, 0x249544c4,
    0x2915adc0, 0x6f5c7311, 0xd914164, 0x833c335b, 0xc9f924fe, 0xd0103e12, 0xdcf1d56c, 0x1fbf9338, 0x60d863fd, 0xec26acb9,
    0x1df3ca8b, 0xd3e83064, 0xd85ec761, 0x4593682a, 0x45937d07, 0x7cb15137, 0x8f0fee2c, 0x4f8cad22, 0xad5ae9f9, 0x2f99487d,
    0x3f36e9eb, 0xf3173067, 0x8be1694c, 0xfca85f37, 0x85570a0f, 0xdba44e42, 0xed118bd4, 0x9ad13445, 0x2c8f585d, 0x26b8023d,
    0x1515690a, 0x8606db07, 0x866b36d2, 0xafdc124c, 0xfd777d10, 0x8a1e36b3, 0xa431c97, 0xf92cb4e2, 0xf06c7d0c, 0xb31cc9c5,
    0x58845073, 0x8f78bb47, 0xfc6e591e, 0x92efaed7, 0x37f7e6cb, 0x49b413fe, 0x19d47b0e, 0x73476e2b, 0x71e39b9, 0xc2e8b28c,
    0x9796c605, 0xa6c64b3e, 0xaafd4bf5, 0x457c1707, 0xaf5d7eeb, 0xeef263f7, 0x5a233fc6, 0xc1502899, 0x4abd22c1, 0xb4776c97,
    0x15db6b4e, 0xe866efc8, 0x4f3a559b, 0xf68da23d, 0xd6db411b, 0x64e8319a, 0xc2d85653, 0x5a6234f3, 0x8ded0196, 0xda08bab5,
    0xd0b2618e, 0xdb154747, 0x34176fd, 0xe9761e01, 0x91c6f7b, 0xd2c32cd4, 0xb3df38c5, 0xcc580310, 0xf1154e1b, 0xe75a1ecc,
    0x222cab9d, 0xfc4bbf2c, 0xfcdb902d, 0x7839cff9, 0xfc44f027, 0x5b6045f0, 0x50123ba4, 0x2598aa01, 0x3de84f2b, 0xd978f05b,
    0x7a50345c, 0x7f140cfc, 0xffa327aa, 0x4f2620ba, 0xaa241750, 0x55b74471, 0x3435bc26, 0x6b7d2c12, 0xb7c3ee82, 0x893f0a48,
    0xe8698056, 0x6a71cb40, 0x23465716, 0x6a61c7be, 0x83b04359, 0xa0c5df1, 0x13dd6e36, 0xae6fa96f, 0xb7124e36, 0x352de4c4,
    0x96fdabcd, 0xb228aef, 0x5b232180, 0x8fdc88b5, 0x5311002e, 0x5e24bd74, 0xaed00beb, 0x3505b2f2, 0x7eb44a6d, 0xb9af7d1a,
    0x12d9349e, 0x6fad293b, 0x233cd846, 0xcaa98ae7, 0xc6600924, 0x4de3f2a2, 0xc592b09b, 0x41cafd63, 0xc81f2704, 0xa8ed4727,
    0xe3527bde, 0xaeb78b92, 0x9e7440e7, 0xea6fdf18, 0x437e1da4, 0x8a1d3ab1, 0xcc5b432d, 0x99a7f3a1, 0x307cd905, 0xa2b39e84,
    0x2992d0cd, 0xf091da38, 0x3c7d99e4, 0x2739ad43, 0xf436756b, 0x658d470e, 0xdeaa2b85, 0x2599aaa6, 0x2fcbba8b, 0xc063eed5,
    0x1a9388af, 0x59e4583f, 0xc01c7e79, 0xccb0881f, 0x740c8546, 0xf1c3d7a9, 0xc129147b, 0xcfbaa278, 0xb193113b, 0x3d05c5e8,
    0xca472de0, 0x555cf530, 0x983479af, 0x52c180a4, 0xafe8d162, 0x1606a8c6, 0x31c41791, 0x4f1e4713, 0xaf7ca6a4, 0xb944a430,
    0xc099b0fb, 0x8218e213, 0x8b710ec5, 0x8b3adf5f, 0xfc12b432, 0x5dfdf658, 0x7c84a1c0, 0xe3f169fb, 0xeeb7d3be, 0x78ec2f4a,
    0x12ae4cd4, 0xf5c6a710, 0xb9b22399, 0xf6a6f438, 0x4a38d692, 0xc8d87db8, 0xc07b6062, 0xa52e3baf, 0xca6f00e8, 0xe410f1b6,
    0x39ee5c25, 0x725cde6a, 0x62af3268, 0x5a39e297, 0x911e0601, 0x1a7cac9d, 0x88b9b7fd, 0xe340b42e, 0x23ba2bb1, 0x5bd7c85e
]

private let markerAtoms = [
    "*", "**", "**", "***", "++", "~~", "==", "||", "*", "+", "~", "=", "|", "`", "```", "\n```\n", "[", "]", "(", ")", "](",
    "https://a.example/x", "http://", "mailto:a@example.com", "javascript:alert(1)", "data:text/html,x", "[a](https://a.example)",
    "](https://a.example)", "- ", "- ", "1. ", "2. ", "> ", "<", ">", "\"", "'", "&", "&lt;", "<script>",
]
private let textAtoms = [
    "a", "b", "word", "7", "कि", "न्दी", "👩🏽‍💻", "❤️", "\u{301}", "\u{200D}", " ", " ", " ", " ", " ", "  ", "\n", "\r", "\r\n",
    "\t", ".", ", ",
]
private let atoms = markerAtoms + textAtoms + textAtoms

private func send(_ text: String, _ mentions: [Mention]) -> String {
    let (text, mentions) = Mention.trimming(text, mentions: mentions)
    return MessageHTML.compose(text, mentions: mentions)
}

private let allowedTag = try! NSRegularExpression(pattern: """
    ^(</?(p|strong|em|u|s|mark|ul|ol|li|blockquote|pre|code)>|</span>|</a>|<ol start="[0-9]+">|<code class="language-[A-Za-z0-9#+.-]+">\
    |<span data-spoiler="true" class="spoiler">\
    |<span class="mention" data-type="(user|channel)Mention" data-id="[^"<>]*" data-label="[^"<>]*">\
    |<a target="_blank" rel="noopener noreferrer nofollow" href="(https?://|mailto:)[^"<>]*">)$
    """, options: [.caseInsensitive])

/// Why the HTML is not what the composer may write, or nil.
private func unsafeHTML(_ html: String) -> String? {
    // By scalars: a combining mark right after ">" makes one Character of the two.
    var open: [String] = []
    var rest = html.unicodeScalars[...]
    while let start = rest.firstIndex(where: { $0 == "<" || $0 == ">" || $0 == "\"" }) {
        guard rest[start] == "<", let end = rest[start...].firstIndex(of: ">") else { return "bare \(rest[start])" }
        let tag = String(String.UnicodeScalarView(rest[start...end]))
        if allowedTag.firstMatch(in: tag, range: NSRange(location: 0, length: tag.utf16.count)) == nil { return "tag \(tag)" }
        let name = String(tag.dropFirst().drop { $0 == "/" }.prefix { $0.isLetter })
        if tag.hasPrefix("</") { if open.popLast() != name { return "crossed \(tag)" } } else { open.append(name) }
        rest = rest[rest.index(after: end)...]
    }
    return open.isEmpty ? nil : "unclosed \(open)"
}

private func occurrences(of part: String, in text: String) -> Int {
    var count = 0
    var rest = NSRange(location: 0, length: text.utf16.count)
    while case let found = (text as NSString).range(of: part, options: .literal, range: rest), found.location != NSNotFound {
        count += 1
        rest = NSRange(location: NSMaxRange(found), length: text.utf16.count - NSMaxRange(found))
    }
    return count
}

/// The blocks a reader sees, with a `<br>` the same as a new paragraph. Written apart from the app's own comparison.
private func seen(_ blocks: [MessageHTML.Block]) -> [MessageHTML.Block] {
    var result: [MessageHTML.Block] = []
    for block in blocks {
        switch block {
        case .paragraph(let inlines):
            var line: [MessageHTML.Inline] = []
            for inline in inlines {
                for (index, part) in inline.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    if index > 0 { result.append(.paragraph(line)); line = [] }
                    if part.isEmpty { continue }
                    var copy = inline
                    copy.text = String(part)
                    if var last = line.last {
                        last.text = copy.text
                        if last == copy { line[line.count - 1].text += copy.text; continue }
                    }
                    line.append(copy)
                }
            }
            result.append(.paragraph(line))
        case .quote(let inner): result.append(.quote(seen(inner)))
        case .list(let ordered, let start, let items): result.append(.list(ordered: ordered, start: start, items: items.map(seen)))
        default: result.append(block)
        }
    }
    return result
}

/// Nil when the message is not editable here, or saving it unchanged keeps what a reader sees. True in `edited` when editable.
private func editChanges(_ source: String, edited: inout Int) -> String? {
    guard case .editable(let draft) = MessageHTML.inspectForEdit(source) else { return nil }
    edited += 1
    let saved = send(draft.text, draft.mentions)
    var before = seen(MessageHTML.parse(source)), after = seen(MessageHTML.parse(saved))
    while before.last == .paragraph([]) { before.removeLast() }
    while after.last == .paragraph([]) { after.removeLast() }
    return before == after ? nil : "\(source.debugDescription) → \(draft.text.debugDescription) → \(saved.debugDescription)"
}

private func lettersAndDigits(_ text: String) -> [Unicode.Scalar] {
    text.unicodeScalars.filter { $0.properties.isAlphabetic || $0.properties.numericType != nil }
}

/// Every draft property for one draft, as the failures found.
private func check(_ text: String, _ mentions: [Mention], edited: inout Int) -> [String] {
    var failures: [String] = []
    let html = MessageHTML.compose(text, mentions: mentions)
    let label = "\(text.debugDescription) \(mentions.map(\.label))"
    // 1. Only allowed tags, escaped text, safe links.
    if let why = unsafeHTML(html) { failures.append("1 \(why): \(label)") }
    // 2. Every letter and digit outside the markers is still there, in order.
    let spans = Formatting.spans(in: text, mentions: mentions)
    let markers = spans.flatMap(\.markers)
    var kept = text.utf16.enumerated().filter { unit in !markers.contains { NSLocationInRange(unit.offset, $0) } }.map(\.element)
    let words = lettersAndDigits(String(decoding: kept, as: UTF16.self))
    kept = []
    var output = lettersAndDigits(MessageHTML.plainText(MessageHTML.parse(html)))[...]
    for word in words {
        guard let index = output.firstIndex(of: word) else { failures.append("2 lost \(word): \(label) → \(html)"); break }
        output = output[(index + 1)...]
    }
    // 3. Every mention outside code and bare addresses is one span. One that cuts a character in two is not a mention.
    let boundaries = Set(text.indices.map { text.utf16.distance(from: text.startIndex, to: $0) } + [text.utf16.count])
    for mention in Mention.sanitized(mentions, in: text) {
        let swallowed = spans.contains { span in
            let isOpaque = switch span.style {
            case .code, .codeBlock: true
            case .link: span.markers.isEmpty
            default: false
            }
            return isOpaque && NSIntersectionRange(span.range, mention.range).length > 0
        }
        guard !swallowed, boundaries.contains(mention.range.location), boundaries.contains(NSMaxRange(mention.range)) else { continue }
        // As before markers: a mention glued to something that starts "http" may be read as part of the address.
        let before = (text as NSString).substring(to: mention.range.location)
        if before.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace).last?.lowercased().contains("http") == true { continue }
        let count = occurrences(of: "data-id=\"\(mention.id)\"", in: html)
        if count != 1 { failures.append("3 mention \(mention.id) \(count) times: \(label) → \(html)") }
    }
    // The composer styles from `spans`, sending writes from the same scanner: they agree.
    func tags(_ tag: String) -> Int { occurrences(of: tag, in: html) }
    func styled(_ style: Formatting.Style) -> Int { spans.count { $0.style == style } }
    for (tag, style) in [
        ("<strong>", Formatting.Style.bold), ("<em>", .italic), ("<u>", .underline), ("<s>", .strikethrough),
        ("<mark>", .highlight), ("data-spoiler", .spoiler), ("<pre>", .codeBlock),
    ] where tags(tag) != styled(style) {
        failures.append("spans \(tag) \(tags(tag)) != \(styled(style)): \(label) → \(html)")
    }
    // 4. Opening it for editing and saving changes nothing, or it is not offered.
    if let why = editChanges(send(text, mentions), edited: &edited) { failures.append("4 \(label): \(why)") }
    return failures
}

// MARK: - Tiptap

private let leaves = [
    "a", "b", "word", " ", " ", "  ", "&nbsp;", "\n", "\n  ", "*", "**", "x * y", "a_b", "++", "~~", "==", "||", "- ", "1. ", "&gt; ",
    "`", "```", "[", "]", "(", ")", "https://a.example/x", "www.a.example", ".", "🎉", "❤️", "कि", "&lt;b&gt;", "&quot;", "&amp;",
]

private func inline(_ random: inout Random, depth: Int) -> String {
    (0..<(1 + random.next(3))).map { _ -> String in
        switch random.next(depth < 3 ? 12 : 6) {
        case 0...4: return random.pick(leaves)
        case 5: return random.next(2) == 0 ? "<br>" : "<br class=\"ProseMirror-trailingBreak\">"
        case 6, 7:
            let tag = random.pick(["strong", "em", "u", "s", "mark"])
            return "<\(tag)>\(inline(&random, depth: depth + 1))</\(tag)>"
        case 8: return "<span data-spoiler=\"true\" class=\"spoiler\">\(inline(&random, depth: depth + 1))</span>"
        case 9:
            let href = random.pick(["https://a.example", "https://a.example/x_(y)", "https://a.example/)", "mailto:a@example.com",
                                    "https://a.example/ü", "https://a.example/x", "javascript:alert(1)"])
            return "<a target=\"_blank\" rel=\"noopener noreferrer nofollow\" href=\"\(href)\">\(inline(&random, depth: depth + 1))</a>"
        case 10:
            let name = random.pick(["Alice", "नीता", "Bo Li", "a*b*"])
            return "<span class=\"mention\" data-type=\"userMention\" data-id=\"u\" data-label=\"\(name)\">@\(name)</span>"
        default: return "<code>\(random.pick(leaves))</code>"
        }
    }.joined()
}

private func block(_ random: inout Random, depth: Int) -> String {
    let space = random.pick(["", "", "", "\n", "\n  ", " "])
    let attribute = random.pick(["", "", "", " class=\"x\"", " dir=\"auto\"", " data-x=\"1\""])
    func paragraph(_ random: inout Random) -> String { "<p\(attribute)>\(inline(&random, depth: 0))</p>" }
    switch random.next(depth < 1 ? 10 : 6) {
    case 0...4: return space + paragraph(&random)
    case 5: return space + "<p></p>"
    case 6:
        let items = (0...random.next(3)).map { _ in "<li>\(space)\(paragraph(&random))\(space)</li>" }.joined(separator: space)
        let tag = random.pick(["ul", "ol", "ol start=\"3\"", "ol start=\"0\""])
        return "<\(tag)>\(space)\(items)\(space)</\(tag.prefix(2))>"
    case 7, 8:
        return "<blockquote>\(space)\((0...random.next(3)).map { _ in block(&random, depth: depth + 1) }.joined())\(space)</blockquote>"
    default: return "<pre><code class=\"language-swift\">\(random.pick(leaves))\n\(random.pick(leaves))</code></pre>"
    }
}

// MARK: -

@Suite struct FormattingFuzzTests {
    /// The first of each kind of failure, shortest first.
    private func report(_ failures: [String]) -> String {
        Dictionary(grouping: failures) { $0.prefix(1) }.sorted { $0.key < $1.key }
            .map { "\($0.value.count)×\n" + $0.value.sorted { $0.count < $1.count }.prefix(6).joined(separator: "\n") }.joined(separator: "\n")
    }

    @Test func randomDrafts() {
        var random = Random(state: 1)
        var failures: [String] = [], edited = 0
        for _ in 0..<3000 {
            let (text, mentions) = draft(&random, atoms: atoms, names: names, length: random.next(2) == 0 ? 8 : 30)
            failures += check(text, mentions, edited: &edited)
        }
        #expect(failures.isEmpty, Comment(rawValue: report(failures)))
        #expect(edited > 250, "only \(edited) editable")
    }

    @Test func randomEditorHTML() {
        var random = Random(state: 2)
        var failures: [String] = [], edited = 0
        for _ in 0..<3000 {
            let source = (0...random.next(3)).map { _ in block(&random, depth: 0) }.joined()
            if let why = editChanges(source, edited: &edited) { failures.append("5 " + why) }
        }
        #expect(failures.isEmpty, Comment(rawValue: report(failures)))
        #expect(edited > 250, "only \(edited) editable")
    }

    @Test func textWithoutMarkersIsSentAsBefore() {
        let samples = plainSamples()
        #expect(samples.count == plainBefore.count)
        let changed = zip(samples, plainBefore).filter { fnv(MessageHTML.compose($0.0.0, mentions: $0.0.1)) != $0.1 }.map(\.0.0)
        #expect(changed.isEmpty, "\(changed.count): \(changed.sorted { $0.count < $1.count }.prefix(5).map(\.debugDescription))")
    }

    @Test(.timeLimit(.minutes(1))) func hostileInputIsLinear() {
        let units = ["*", "||", "`", "[", "](", "[a](", "[a](https://", "*+", "*a+a~a=a|",
                     "**a ", "a** ", "**a ~~b ==c ||d ++e *f ", "[**", "https://a.b/**", "**https://a.b" + String(repeating: "**.", count: 600)]
        func time(_ text: String) -> Duration {
            ContinuousClock().measure {
                let html = MessageHTML.escape(text)
                _ = Formatting.spans(in: text)
                _ = MessageHTML.inspectForEdit(html)
            }
        }
        var slow: [String] = []
        for unit in units {
            let small = time(String(repeating: unit, count: max(1, 20_000 / unit.count)))
            let large = time(String(repeating: unit, count: max(1, 200_000 / unit.count)))
            print("linear \(unit.prefix(24)): \(small) \(large)")
            if large > max(small * 25, .seconds(1)) { slow.append("\(unit.prefix(24)): \(small) → \(large)") }
        }
        #expect(slow.isEmpty, "\(slow)")
    }
}
