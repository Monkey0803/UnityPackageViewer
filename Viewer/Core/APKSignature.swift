import Foundation

// Read signer metadata before a nested APK's temporary file is removed. No trust evaluation.
struct APKSignature: Sendable {
    let scheme: String
    let certificate: CertificateInfo?

    static func read(_ url: URL) throws -> [Self] {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let size = Int(exactly: try file.seekToEnd()) else { return [] }
        func read(_ offset: Int, _ length: Int) throws -> Data {
            guard offset >= 0, offset <= size - length else { throw ViewerError("APK 签名偏移无效") }
            try file.seek(toOffset: UInt64(offset))
            guard let data = try file.read(upToCount: length), data.count == length else {
                throw ViewerError("APK 签名数据不完整")
            }
            return data
        }
        let tail = try read(max(0, size - 65557), min(size, 65557))
        guard let end = tail.range(of: Data([80, 75, 5, 6]), options: .backwards)?.lowerBound,
              end + 22 <= tail.count, end + 22 + tail.integer(end + 20, 2) == tail.count else { return [] }
        let directory = tail.integer(end + 16, 4)
        guard directory >= 32, directory <= size - tail.count + end else { return [] }
        let footer = try read(directory - 24, 24)
        guard footer.suffix(16).elementsEqual("APK Sig Block 42".utf8) else { return [] }
        let length = footer.integer(0, 8)
        guard length >= 24, length <= SigningDocument.limit, length <= directory - 8 else { return [] }
        let data = try read(directory - length - 8, length - 16)
        guard data.integer(0, 8) == length else { return [] }
        var offset = 8, result = [Self]()
        while offset + 12 <= data.count, result.count < 8 {
            try Task.checkCancellation()
            let size = data.integer(offset, 8)
            guard size >= 4, size <= data.count - offset - 8 else { break }
            let end = offset + 8 + size
            defer { offset = end }
            let names = [0x7109871a: "v2", 0xf05368c0: "v3", 0x1b93ad61: "v3.1"]
            guard let scheme = names[data.integer(offset + 8, 4)] else { continue }
            var payload = data[(offset + 12)..<end]
            var signers = payload.nextField() ?? Data()
            while result.count < 8, var signer = signers.nextField(),
                  var signed = signer.nextField(), signed.nextField() != nil,
                  var chain = signed.nextField(), let leaf = chain.nextField() {
                let cert = try? SigningDocument.parse(Data(leaf), name: "signer.cer").certificates.first
                result.append(Self(scheme: scheme, certificate: cert))
            }
        }
        return result
    }
}

private extension Data {
    func integer(_ offset: Int, _ width: Int) -> Int {
        let raw = self[offset..<(offset + width)].reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return Int(clamping: raw)
    }

    mutating func nextField() -> Data? {
        guard count >= 4 else { return nil }
        let length = integer(startIndex, 4)
        guard length <= count - 4 else { return nil }
        self = dropFirst(4)
        defer { self = dropFirst(length) }
        return prefix(length)
    }
}
