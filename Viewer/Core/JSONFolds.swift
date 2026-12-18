import Foundation

/// Locations are UTF-16 offsets, matching NSTextView and NSTextFinder.
struct JSONFolds {
    struct Region {
        let interior: NSRange
        let lastLine: Int
    }

    struct Replacement {
        let source: NSRange
        let visible: NSRange
    }

    let source: String
    private(set) var regions = [Int: Region]()
    private(set) var collapsed = Set<Int>()
    private(set) var replacements = [Replacement]()
    private(set) var lineNumbers = [Int]()
    let lineCount: Int

    init(_ source: String, lines: Bool) {
        self.source = source
        // Both formatters end an opening line with the delimiter and put the
        // closing delimiter first on its own line. Quoted strings end in a quote.
        // JSONL separates records with a blank line, including malformed records.
        let text = source as NSString
        var starts = [0]
        var stack = [(line: Int, offset: Int, close: unichar)]()
        for (offset, unit) in source.utf16.enumerated() where unit == 10 { starts.append(offset + 1) }
        lineCount = starts.count
        for (index, start) in starts.enumerated() {
            let end = index + 1 < starts.count ? starts[index + 1] - 1 : text.length
            guard start < end else {
                if lines { stack.removeAll(keepingCapacity: true) }
                continue
            }
            let last = text.character(at: end - 1)
            if last == 0x7B || last == 0x5B { // { or [
                stack.append((index + 1, end, last == 0x7B ? 0x7D : 0x5D))
            } else if let open = stack.last {
                var first = start
                while first < end && text.character(at: first) == 32 { first += 1 }
                guard first < end, text.character(at: first) == open.close else { continue }
                stack.removeLast()
                regions[open.line] = Region(interior: NSRange(location: open.offset, length: first - open.offset),
                                            lastLine: index + 1)
            }
        }
    }

    mutating func toggle(_ line: Int) {
        guard regions[line] != nil else { return }
        if !collapsed.insert(line).inserted { collapsed.remove(line) }
    }

    mutating func setAll(collapsed: Bool) {
        self.collapsed = collapsed ? Set(regions.keys) : []
    }

    mutating func reveal(_ range: NSRange) -> Bool {
        let before = collapsed.count
        collapsed = collapsed.filter { line in
            guard let region = regions[line] else { return false }
            return NSIntersectionRange(region.interior, range).length == 0
        }
        return before != collapsed.count
    }

    /// Only visible replacements participate in offset conversion. Nested folds
    /// remain in 'collapsed' while a parent hides them.
    mutating func render() -> String {
        replacements.removeAll(keepingCapacity: true)
        lineNumbers.removeAll(keepingCapacity: true)
        guard !collapsed.isEmpty else { return source }
        let text = source as NSString
        let result = NSMutableString(capacity: text.length)
        var cursor = 0
        var line = 1
        let marker = " … "
        while line <= lineCount {
            lineNumbers.append(line)
            guard collapsed.contains(line), let region = regions[line] else { line += 1; continue }
            let range = region.interior
            result.append(text.substring(with: NSRange(location: cursor, length: range.location - cursor)))
            replacements.append(Replacement(source: range, visible: NSRange(location: result.length,
                                                                            length: marker.utf16.count)))
            result.append(marker)
            cursor = NSMaxRange(range)
            line = region.lastLine + 1
        }
        result.append(text.substring(from: cursor))
        return result as String
    }

    func sourceRange(_ range: NSRange) -> NSRange { convert(range, toSource: true) }
    func visibleRange(_ range: NSRange) -> NSRange { convert(range, toSource: false) }

    private func convert(_ range: NSRange, toSource: Bool) -> NSRange {
        func offset(_ value: Int, end: Bool) -> Int {
            var low = 0, high = replacements.count
            while low < high {
                let mid = (low + high) / 2
                let r = replacements[mid]
                if (toSource ? r.visible : r.source).location < value { low = mid + 1 }
                else { high = mid }
            }
            guard low > 0 else { return value }
            let r = replacements[low - 1]
            let (from, to) = toSource ? (r.visible, r.source) : (r.source, r.visible)
            if value < NSMaxRange(from) { return end ? NSMaxRange(to) : to.location }
            return NSMaxRange(to) + (value - NSMaxRange(from))
        }
        let start = offset(range.location, end: false)
        let end = range.length == 0 ? start : offset(NSMaxRange(range), end: true)
        return NSRange(location: start, length: end - start)
    }
}
