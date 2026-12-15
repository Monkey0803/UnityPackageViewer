import XCTest
import Foundation

final class ViewerTests: XCTestCase {
    private let fm = FileManager.default
    private let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var sample: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("mn_test1210.unitypackage")
    }

    override func setUpWithError() throws {
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: temp) }

    private func tar(_ args: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = args
        process.environment = ["COPYFILE_DISABLE":"1"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus,0)
        return out
    }

    private func fixture(_ path: String, asset: Data? = Data("test".utf8), folder: Bool = false) throws -> URL {
        let dir = temp.appendingPathComponent("input/0123456789abcdef0123456789abcdef")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try asset?.write(to: dir.appendingPathComponent("asset"))
        try Data(path.utf8).write(to: dir.appendingPathComponent("pathname"))
        if folder { try Data("folderAsset: yes\n".utf8).write(to: dir.appendingPathComponent("asset.meta")) }
        let url = temp.appendingPathComponent("package.unitypackage")
        _ = try tar(["--format","ustar","--gid","0","--uid","0","-czf",url.path,"-C",dir.deletingLastPathComponent().path,"."])
        return url
    }

    private func realPackage() throws -> Archive {
        try XCTSkipUnless(fm.fileExists(atPath: sample.path), "需在工程根目录放置本地样例包")
        return try Archive(sample)
    }

    func testOriginalBytes() throws {
        let a = try realPackage()
        let original = try Data(contentsOf: sample)
        XCTAssertEqual(a.entries.count, 4)
        XCTAssertEqual(Node.tree(a.entries).first?.children?.count, 2)
        XCTAssertEqual(try a.export(a.entries, to: temp, metadata: true, conflict: .keep),8)
        for item in a.entries {
            for suffix in ["",".meta"] {
                let expected = try tar(["-xOf",sample.path,item.id+"/asset"+suffix])
                XCTAssertEqual(try Data(contentsOf: temp.appendingPathComponent(item.path+suffix)), expected)
            }
        }
        XCTAssertEqual(try Data(contentsOf: sample),original)
    }

    func testSelectionAndConflicts() throws {
        let a = try realPackage()
        let one = a.selection("Assets/Plugins/Android/assets/google-services.json")
        XCTAssertEqual(try a.export(one,to: temp,metadata:false,conflict:.keep),1)
        XCTAssertFalse(fm.fileExists(atPath: temp.appendingPathComponent(one[0].path+".meta").path))
        XCTAssertEqual(try a.export(one,to:temp,metadata:true,conflict:.skip),0)
        XCTAssertEqual(try a.export(one,to:temp,metadata:true,conflict:.keep),2)
        XCTAssertTrue(fm.fileExists(atPath: temp.appendingPathComponent("Assets/Plugins/Android/assets/google-services 2.json.meta").path))
        XCTAssertEqual(try a.export(a.selection("Assets/Plugins"),to:temp,metadata:false,conflict:.replace),2)
    }

    func testPreviews() throws {
        let a = try realPackage()
        for item in a.entries {
            let preview = Preview.load(a,try XCTUnwrap(item.asset),name:item.name)
            switch (item.name as NSString).pathExtension {
            case "json": guard case .text(_, .some, false) = preview else { return XCTFail() }
            case "plist": guard case .plist(let tree,_) = preview else { return XCTFail() }
                XCTAssertFalse(tree.children?.isEmpty ?? true)
            case "png": guard case .image(_,96,96) = preview else { return XCTFail() }
            default: XCTFail()
            }
        }
    }

    func testUnsafePaths() throws {
        for bad in ["../secret","/etc/hosts","Assets/../x","a//b","C:/test","a\\b","./x",""] {
            XCTAssertThrowsError(try Archive.validate(bad))
        }
        XCTAssertThrowsError(try Archive(fixture("../x")))
    }

    func testRejectSymlink() throws {
        let a = try Archive(fixture("Assets/text"))
        try fm.createSymbolicLink(at: temp.appendingPathComponent("Assets"), withDestinationURL:temp)
        XCTAssertThrowsError(try a.export(a.entries,to:temp,metadata:false,conflict:.replace))
        XCTAssertFalse(fm.fileExists(atPath:temp.appendingPathComponent("text").path))
    }

    func testMissingAsset() throws { XCTAssertThrowsError(try Archive(fixture("Assets/x",asset:nil))) }

    func testEmptyDirectory() throws {
        let a = try Archive(fixture("Assets/空文件夹",asset:nil,folder:true))
        XCTAssertTrue(a.entries[0].folder)
        XCTAssertEqual(try a.export(a.entries,to:temp,metadata:true,conflict:.keep),1)
        XCTAssertTrue(fm.fileExists(atPath:temp.appendingPathComponent("Assets/空文件夹").path))
        XCTAssertEqual(try a.export(a.entries,to:temp,metadata:true,conflict:.keep),1)
        XCTAssertTrue(fm.fileExists(atPath:temp.appendingPathComponent("Assets/空文件夹 2").path))
        XCTAssertTrue(fm.fileExists(atPath:temp.appendingPathComponent("Assets/空文件夹 2.meta").path))
    }

    func testPreviewLimitAndUnicode() throws {
        let bytes = Data(repeating:65,count:2 << 20)
        let a = try Archive(fixture("Assets/测试.cs",asset:bytes))
        let item = try XCTUnwrap(a.entries.first)
        guard case .text(let text,_,true) = Preview.load(a,try XCTUnwrap(item.asset),name:item.name)
        else { return XCTFail() }
        XCTAssertEqual(text.utf8.count,1 << 20)
        try a.export([item],to:temp,metadata:false,conflict:.keep)
        XCTAssertEqual(try Data(contentsOf:temp.appendingPathComponent("Assets/测试.cs")),bytes)
    }

    func testCorruptionAndSizeLimit() throws {
        let url = try fixture("Assets/a")
        XCTAssertThrowsError(try Archive(url,limit:1024))
        let data = try Data(contentsOf:url)
        try data.dropLast(8).write(to:url)
        XCTAssertThrowsError(try Archive(url))
        try Data("bad".utf8).write(to:url)
        XCTAssertThrowsError(try Archive(url))
    }
}

extension ViewerTests {
    @MainActor
    private func dropped(_ url: URL) async throws -> URL {
        let provider = NSItemProvider(object: url as NSURL)
        return try await withCheckedThrowingContinuation { continuation in
            PackageDrop.receive(provider) { continuation.resume(with: $0) }
        }
    }

    @MainActor
    func testDropPackage() async throws {
        let url = temp.appendingPathComponent("测试 文件 #1.UNITYPACKAGE")
        try fm.copyItem(at: fixture("Assets/测试.cs"), to: url)
        let received = try await dropped(url)
        XCTAssertEqual(received.path, url.path)
        XCTAssertEqual(try Archive(received).entries.first?.path,"Assets/测试.cs")
    }

    @MainActor
    func testDropSample() async throws {
        try XCTSkipUnless(fm.fileExists(atPath:sample.path))
        let received = try await dropped(sample)
        XCTAssertEqual(try Archive(received).entries.count,4)
    }

    @MainActor
    func testRejectNonPackageDrop() async {
        for bad in [temp.appendingPathComponent("test.txt"),URL(string:"https://example.org/file.unitypackage")!] {
            do {
                _ = try await dropped(bad)
                XCTFail("不应接受无效文件")
            } catch { XCTAssertTrue(error is ViewerError) }
        }
    }
}
