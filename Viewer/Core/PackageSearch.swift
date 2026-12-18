import Foundation

struct SearchHit: Identifiable, Sendable {
    let id: Int
    let path: String
    let metadata: Bool
    let slice: Slice
    let line: Int
    let range: NSRange
    let before: String
    let match: String
    let after: String
    var snippet: String { before + match + after }
    var name: String { path + (metadata ? ".meta" : "") }

    struct Context: Sendable {
        let text: String
        let firstLine: Int
        let selection: NSRange
        let clipped: Bool
    }

    func context(in archive: Archive) throws -> Context {
        try Task.checkCancellation()
        guard let source = PackageSearch.source(archive, slice), NSMaxRange(range) <= source.length else {
            throw ViewerError("无法读取命中位置")
        }
        // Bound TextKit layout even for a minified single-line document.
        let radius = 128 << 10
        var start = max(0, range.location - radius)
        var end = min(source.length, range.location + radius)
        if start > 0 {
            let newline = source.range(of: "\n", range: NSRange(location: start, length: range.location - start))
            if newline.location != NSNotFound { start = NSMaxRange(newline) }
            else if CFStringIsSurrogateLowCharacter(source.character(at: start)) { start -= 1 }
        }
        if end < source.length, CFStringIsSurrogateLowCharacter(source.character(at: end)) { end += 1 }
        let text = source.substring(with: NSRange(location: start, length: end - start))
        let before = source.substring(with: NSRange(location: start, length: range.location - start))
        let offset = before.utf8.count { $0 == 10 }
        return Context(text: text, firstLine: line - offset,
                       selection: NSRange(location: range.location - start, length: min(range.length, end - range.location)),
                       clipped: start > 0 || end < source.length)
    }
}

struct PackageSearch: Equatable, Sendable {
    var query = ""
    var extensions = ""
    var regex = false
    var caseSensitive = false

    struct Results: Sendable {
        var hits = [SearchHit]()
        var searched = 0
        var oversized = 0
        var limited = false
    }

    static let maxBytes = 32 << 20
    static let maxHits = 2000

    fileprivate static func source(_ archive: Archive, _ slice: Slice) -> NSString? {
        guard slice.size <= maxBytes else { return nil }
        let data = archive.read(slice)
        guard !data.contains(0), !SigningDocument.containsPrivateKey(data),
              var text = String(data: data, encoding: .utf8) else { return nil }
        if data.contains(13) {
            text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        return text as NSString
    }

    func run(in archive: Archive) throws -> Results {
        try Task.checkCancellation()
        var result = Results()
        guard !query.isEmpty else { return result }
        guard query.utf16.count <= 1024, extensions.utf16.count <= 1024 else {
            throw ViewerError("搜索条件过长，请缩短后重试")
        }
        let pattern = regex ? query : NSRegularExpression.escapedPattern(for: query)
        let expression: NSRegularExpression
        do {
            expression = try NSRegularExpression(pattern: pattern,
                options: caseSensitive ? [.anchorsMatchLines] : [.anchorsMatchLines, .caseInsensitive])
        } catch { throw ViewerError("正则表达式无效，请检查括号、转义和量词") }
        let types = Set(extensions.lowercased().split { $0.isWhitespace || ",，;；".contains($0) }
            .map { String($0.drop(while: { $0 == "*" || $0 == "." })) }.filter { !$0.isEmpty })
        for entry in archive.entries {
            try Task.checkCancellation()
            for (metadata, candidate) in [(false, entry.asset), (true, entry.meta)] {
                guard let slice = candidate, slice.size > 0 else { continue }
                let name = entry.name.lowercased() + (metadata ? ".meta" : "")
                guard types.isEmpty || types.contains(where: { name.hasSuffix("." + $0) }),
                      !SigningDocument.supports(name), ArchiveFormat.detect(name) == nil else { continue }
                if slice.size > Self.maxBytes { result.oversized += 1; continue }
                try autoreleasepool {
                    let prefix = archive.read(slice, maximum: 4096)
                    guard !prefix.contains(0), let source = Self.source(archive, slice) else { return }
                    result.searched += 1
                    try scan(source, expression: expression, entry: entry, metadata: metadata,
                             slice: slice, result: &result)
                }
                if result.limited { return result }
            }
        }
        return result
    }

    private func scan(_ source: NSString, expression: NSRegularExpression, entry: Resource,
                      metadata: Bool, slice: Slice, result: inout Results) throws {
        let deadline = ContinuousClock.now + .seconds(2)
        var timedOut = false
        var line = 1, cursor = 0
        var hits = [SearchHit]()
        let base = result.hits.count
        expression.enumerateMatches(in: source as String, options: [.reportProgress, .reportCompletion],
                                    range: NSRange(location: 0, length: source.length)) { match, flags, stop in
            if Task.isCancelled || flags.contains(.internalError) || ContinuousClock.now > deadline {
                timedOut = !Task.isCancelled
                stop.pointee = true
                return
            }
            guard let range = match?.range, range.length > 0 else { return }
            let prefix = NSRange(location: cursor, length: range.location - cursor)
            line += source.substring(with: prefix).utf8.count { $0 == 10 }
            cursor = range.location
            let left = max(0, cursor - 12)
            let right = min(source.length, cursor + 100)
            let matchEnd = min(NSMaxRange(range), right)
            let prefixText = source.substring(with: NSRange(location: left, length: cursor - left))
            let before = prefixText.components(separatedBy: "\n").last ?? ""
            let matched = source.substring(with: NSRange(location: cursor, length: matchEnd - cursor))
            let suffix = source.substring(with: NSRange(location: matchEnd, length: right - matchEnd))
            hits.append(SearchHit(id: base + hits.count, path: entry.path, metadata: metadata,
                                  slice: slice, line: line, range: range, before: before,
                                  match: matched.replacingOccurrences(of: "\n", with: "↵"),
                                  after: String(suffix.prefix { $0 != "\n" })))
            if base + hits.count == Self.maxHits { stop.pointee = true }
        }
        try Task.checkCancellation()
        if timedOut { throw ViewerError("匹配耗时过长，请简化表达式或缩小文件范围") }
        result.hits += hits
        result.limited = result.hits.count == Self.maxHits
    }
}
