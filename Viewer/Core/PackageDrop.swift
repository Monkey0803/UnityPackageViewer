import Foundation
import UniformTypeIdentifiers

enum PackageDrop {
    static func accepts(_ url: URL) -> Bool {
        url.isFileURL && !url.hasDirectoryPath && ArchiveFormat.detect(url.lastPathComponent) != nil
    }

    static func receive(_ provider: NSItemProvider,
                        completion: @escaping @MainActor @Sendable (Result<URL, ViewerError>) -> Void) {
        provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
            let result: Result<URL, ViewerError>
            if let data, let url = URL(dataRepresentation: data, relativeTo: nil),
               accepts(url) {
                result = .success(url)
            } else {
                result = .failure(ViewerError("请拖入支持的本地开发包或压缩包"))
            }
            Task { @MainActor in completion(result) }
        }
    }
}
