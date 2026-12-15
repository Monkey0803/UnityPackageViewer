import Foundation
import UniformTypeIdentifiers

enum PackageDrop {
    static func receive(_ provider: NSItemProvider,
                        completion: @escaping @MainActor @Sendable (Result<URL, ViewerError>) -> Void) {
        provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
            let result: Result<URL, ViewerError>
            if let data, let url = URL(dataRepresentation: data, relativeTo: nil),
               url.isFileURL, url.pathExtension.lowercased() == "unitypackage" {
                result = .success(url)
            } else {
                result = .failure(ViewerError("请拖入本地 .unitypackage 文件"))
            }
            Task { @MainActor in completion(result) }
        }
    }
}
