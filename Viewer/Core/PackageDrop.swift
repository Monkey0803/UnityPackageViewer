import Foundation
import UniformTypeIdentifiers

enum PackageDrop {
    static func accepts(_ url: URL) -> Bool { ViewerFile.accepts(url) }

    static func receive(_ provider: NSItemProvider,
                        completion: @escaping @MainActor @Sendable (Result<URL, ViewerError>) -> Void) {
        provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
            let result: Result<URL, ViewerError>
            if let data, let url = URL(dataRepresentation: data, relativeTo: nil),
               accepts(url) {
                result = .success(url)
            } else {
                result = .failure(ViewerError("请拖入支持的归档、二进制库、描述文件或证书"))
            }
            Task { @MainActor in completion(result) }
        }
    }
}
