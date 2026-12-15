import SwiftUI
import XCTest
import AppKit
import Foundation

final class PackLensTests: XCTestCase {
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

    @MainActor
    func testPreviews() throws {
        let a = try realPackage()
        for item in a.entries {
            let preview = Preview.load(a,try XCTUnwrap(item.asset),name:item.name)
            switch (item.name as NSString).pathExtension {
            case "json": guard case .text(_, .some, false) = preview else { return XCTFail() }
            case "plist": guard case .plist(let tree,_) = preview else { return XCTFail() }
                let children = try XCTUnwrap(tree.children)
                XCTAssertFalse(children.isEmpty)
                let outline = PropertyOutline(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
                outline.display(tree)
                XCTAssertEqual(outline.numberOfRows, children.count + 1)
                XCTAssertEqual(outline.tableColumns.map(\.title), ["Key", "Type", "Value"])
                for (index, child) in children.enumerated() {
                    for (column, text) in [child.key, child.type, child.value].enumerated() {
                        let field = outline.view(atColumn: column, row: index + 1, makeIfNecessary: true) as? NSTextField
                        XCTAssertEqual(field?.stringValue, text)
                        XCTAssertEqual(field?.toolTip, text)
                    }
                }
            case "png": guard case .image(_,96,96) = preview else { return XCTFail() }
            default: XCTFail()
            }
        }
    }

    func testPropertyListTypes() throws {
        let values: [Any] = [true, false, 1, 0, 2.5, "001", Date(timeIntervalSince1970: 0),
                             Data([1, 2]), [String: String](), [String]()]
        for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            let bytes = try PropertyListSerialization.data(fromPropertyList: values, format: format, options: 0)
            let root = PropertyNode("Root", try PropertyListSerialization.propertyList(from: bytes, format: nil))
            let nodes = try XCTUnwrap(root.children)
            XCTAssertEqual(root.value, "(10 items)")
            XCTAssertEqual(nodes.map(\.key), values.indices.map { "Item \($0)" })
            XCTAssertEqual(nodes.map(\.type), ["Boolean", "Boolean", "Number", "Number", "Number",
                                              "String", "Date", "Data", "Dictionary", "Array"])
            XCTAssertEqual(nodes.map(\.value), ["YES", "NO", "1", "0", "2.5", "001",
                                               "1970-01-01T00:00:00Z", "2 B", "(0 items)", "(0 items)"])
        }
    }

    @MainActor
    func testPropertyOutlineExpansion() throws {
        let root = PropertyNode("Root", ["CFBundleURLTypes": [["CFBundleURLName": "app"]]])
        let array = try XCTUnwrap(root.children?.first)
        let outline = PropertyOutline(frame: NSRect(x: 0, y: 0, width: 640, height: 300))
        outline.display(root)
        XCTAssertEqual(array.key, "CFBundleURLTypes")
        XCTAssertEqual(array.value, "(1 item)")
        XCTAssertEqual(outline.numberOfRows, 2)
        outline.expandItem(array)
        outline.display(root)
        XCTAssertEqual(outline.numberOfRows, 3)
        outline.expandItem(try XCTUnwrap(array.children?.first))
        XCTAssertEqual((outline.item(atRow: 3) as? PropertyNode)?.key, "CFBundleURLName")
        outline.collapseItem(root)
        XCTAssertEqual(outline.numberOfRows, 1)
        let empty = PropertyNode("Root", [String]())
        outline.display(empty)
        XCTAssertFalse(outline.isExpandable(empty))
        XCTAssertEqual(outline.numberOfRows, 1)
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

extension PackLensTests {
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

extension PackLensTests {
    private func package(_ name: String, files: [String: Data]) throws -> URL {
        let root = temp.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root.appendingPathComponent("空目录"), withIntermediateDirectories: true)
        for (path, bytes) in files {
            let target = root.appendingPathComponent(path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: target)
        }
        let url = temp.appendingPathComponent(name)
        let kind = ArchiveFormat.detect(name)
        let options = kind == .tar ? ["-cf"] : kind == .tgz ? ["-czf"] : ["--format","zip","-cf"]
        _ = try tar(options + [url.path,"-C",root.path,"."])
        return url
    }

    @MainActor
    func testFormats() async throws {
        let path = "package/中文/a.meta"
        let content = Data([0,1,2,255])
        for ext in ["tgz","tar.gz","tar","zip","aar","jar","apk","aab","ipa"] {
            let url = try package("SDK." + ext, files: [path: content])
            let droppedURL = try await dropped(url)
            let archive = try Archive(droppedURL)
            let root = temp.appendingPathComponent(ext)
            XCTAssertEqual(try archive.export(archive.entries, to: root, metadata: false, conflict: .keep), 1)
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(path)), content)
            XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("空目录").path))
            XCTAssertThrowsError(try Archive(url, limit: 3))
        }
    }

    func testZipSkipsLinksAndExportsRegularFiles() throws {
        let zip = temp.appendingPathComponent("mixed.zip")
        let before = Data("first".utf8)
        let after = Data(repeating: 42, count: 2 << 20)
        try before.write(to: temp.appendingPathComponent("first"))
        try after.write(to: temp.appendingPathComponent("last"))
        try fm.createSymbolicLink(atPath: temp.appendingPathComponent("alias").path, withDestinationPath: "first")
        try fm.createSymbolicLink(atPath: temp.appendingPathComponent("outside").path, withDestinationPath: "../missing")
        _ = try tar(["--format", "zip", "-cf", zip.path, "-C", temp.path, "first", "alias", "outside", "last"])
        let size = before.count + after.count
        let archive = try Archive(zip, limit: size)
        XCTAssertEqual(archive.skippedCount, 2)
        XCTAssertEqual(archive.entries.map(\.path), ["first", "last"])
        XCTAssertEqual(archive.fileSize, size)
        XCTAssertThrowsError(try Archive(zip, limit: size - 1))
        let destination = temp.appendingPathComponent("export")
        XCTAssertEqual(try archive.export(archive.entries, to: destination, metadata: false, conflict: .keep), 2)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: destination.path).sorted(), ["first", "last"])
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("first")), before)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("last")), after)
    }

    func testZipWithOnlyLinksExplainsWhyItCannotOpen() throws {
        let zip = temp.appendingPathComponent("links.zip")
        try fm.createSymbolicLink(atPath: temp.appendingPathComponent("alias").path, withDestinationPath: "missing")
        _ = try tar(["--format", "zip", "-cf", zip.path, "-C", temp.path, "alias"])
        XCTAssertThrowsError(try Archive(zip)) {
            XCTAssertTrue($0.localizedDescription.contains("已跳过 1 个链接或特殊文件"))
        }
    }

    func testInvalidArchives() throws {
        let url = try package("bad.zip", files: ["a": Data("a".utf8)])
        let bytes = try Data(contentsOf: url)
        try bytes.prefix(30).write(to: url)
        XCTAssertThrowsError(try Archive(url))
        let duplicate = try package("duplicate.tar", files: ["a": Data()])
        _ = try tar(["-rf", duplicate.path, "-C", temp.path, "bad.zip","bad.zip"])
        XCTAssertThrowsError(try Archive(duplicate))
        try fm.createSymbolicLink(at: temp.appendingPathComponent("link"), withDestinationURL: url)
        _ = try tar(["-cf",duplicate.path,"-C",temp.path,"link"])
        XCTAssertThrowsError(try Archive(duplicate))
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = temp
        zip.arguments = ["-q","-P","fixture","encrypted.zip","bad.zip"]
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        XCTAssertThrowsError(try Archive(temp.appendingPathComponent("encrypted.zip"))) {
            XCTAssertTrue($0.localizedDescription.contains("加密"))
        }
    }
}

extension PackLensTests {
    func testDocuments() throws {
        XCTAssertEqual(DocumentPreview.rows("a,\"b,c\"\r\n\"d\"\"e\",\"f\ng\"", separator: ","),
                       [["a","b,c"],["d\"e","f\ng"]])
        XCTAssertNil(DocumentPreview.rows("\"bad", separator: ","))
        XCTAssertEqual(DocumentPreview.rows("a\tb\t", separator: "\t"), [["a","b",""]])
        let md = try XCTUnwrap(DocumentPreview.markdown("# Heading\n**正文** [link](https://example.org)"))
        XCTAssertTrue(String(md.characters).contains("Heading\n正文 link"))
        XCTAssertTrue(md.runs.allSatisfy { $0.link == nil })
        let files = ["a.asmdef":Data("{}".utf8),"b.entitlements":try PropertyListSerialization.data(
            fromPropertyList: ["test":true], format: .binary, options: 0)]
        let a = try Archive(package("docs.zip", files: files))
        for entry in a.entries where !entry.folder {
            let preview = Preview.load(a, try XCTUnwrap(entry.asset), name: entry.name)
            switch preview {
            case .text(_, .some, false): XCTAssertEqual(entry.name, "a.asmdef")
            case .plist: XCTAssertEqual(entry.name, "b.entitlements")
            default: XCTFail()
            }
        }
    }
}

extension PackLensTests {
    func testBinaryAndroidManifest() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Manifest.axml")
        let data = try Data(contentsOf: fixture)
        let apk = try Archive(package("test.apk", files: ["AndroidManifest.xml": data]))
        let nodes = apk.analysis(for: try XCTUnwrap(apk.entries.first { !$0.folder }))
        let labels = nodes.flatMap { [$0.label] + ($0.children ?? []).map(\.label) }
        for expected in ["package · org.example.packlens", "versionCode · 42", "versionName · 1.2",
                         "minSdkVersion · 23", "targetSdkVersion · 35", "android.permission.INTERNET",
                         ".Main", ".Sync", ".Receiver", ".Data"] {
            XCTAssertTrue(labels.contains(expected), "\(expected) in \(labels)")
        }
        for length in [0,7,60,data.count-1] {
            XCTAssertThrowsError(try Manifest(data: data.prefix(length)).analyze())
        }
        var malformed = data
        malformed[12...15] = Data(repeating: 0xff, count: 4)
        XCTAssertThrowsError(try Manifest(data: malformed).analyze())
    }

    func testIPA() throws {
        let info = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier":"test.packlens", "CFBundleVersion":"3", "MinimumOSVersion":"16.0"
        ], format: .binary, options: 0)
        let app = "Payload/Example.app/"
        let a = try Archive(package("test.ipa", files: [app+"Info.plist":info,
            app+"Frameworks/F.framework/F":Data(),app+"Frameworks/foo.dylib":Data(),
            app+"App.entitlements":info]))
        let nodes = a.analysis(for: try XCTUnwrap(a.entries.first { $0.name == "Info.plist" }))
        XCTAssertTrue(nodes.contains { $0.label.hasSuffix("test.packlens") })
        XCTAssertTrue(nodes.contains { $0.children?.count == 2 })
        XCTAssertEqual(nodes.last?.children?.first?.target,app+"App.entitlements")
    }

    func testUnityAnalysis() throws {
        let guid = String(repeating: "a", count: 32)
        let yaml = """
        %YAML 1.1
        --- !u!1 &1
        GameObject:
          m_Name: Parent
        --- !u!4 &2
        Transform:
          m_GameObject: {fileID: 1}
          m_Father: {fileID: 0}
        --- !u!1 &3
        GameObject:
          m_Name: Child
        --- !u!224 &4
        RectTransform:
          m_GameObject: {fileID: 3}
          m_Father: {fileID: 2}
        --- !u!114 &5
        MonoBehaviour:
          m_GameObject: {fileID: 3}
          m_Script: {fileID: 11500000, guid: \(guid), type: 3}
        """
        let a = try Archive(package("package.tgz",files: ["a.prefab":Data(yaml.utf8),
            "file.cs.meta":Data("guid: \(guid)".utf8),"file.cs":Data()]))
        let roots = a.analysis(for: try XCTUnwrap(a.entries.first { $0.name == "a.prefab" }))
        XCTAssertEqual(roots.map(\.label),["Parent"])
        let child = try XCTUnwrap(roots.first?.children?.last)
        XCTAssertEqual(child.label, "Child")
        XCTAssertEqual(child.children?.last?.children?.last?.target,"file.cs")
    }

    @MainActor
    func testNestedNavigation() async throws {
        let jar = try package("classes.jar",files:["demo/A.class":Data([1,2,3])])
        let aar = try package("demo.aar",files:["lib/classes.jar":try Data(contentsOf:jar)])
        let session = Session()
        session.load(aar)
        await session.operation?.value
        session.query = "classes"
        session.enter("lib/classes.jar")
        await session.operation?.value
        XCTAssertEqual(session.archive?.format,.jar)
        XCTAssertEqual(session.selection,"demo/A.class")
        XCTAssertEqual(session.parents.count,1)
        let copy = session.copyForWindow()
        XCTAssertTrue(copy.archive === session.archive)
        XCTAssertEqual(copy.selection, session.selection)
        XCTAssertEqual(copy.expanded, session.expanded)
        copy.back(to: 0)
        XCTAssertEqual(copy.query, "classes")
        XCTAssertEqual(copy.selection, "lib/classes.jar")
        XCTAssertEqual(session.archive?.format, .jar)
        session.back(to: 0)
        XCTAssertEqual(session.archive?.format,.aar)
        XCTAssertEqual(session.selection,"lib/classes.jar")
        XCTAssertEqual(session.expanded,["lib"])
        XCTAssertEqual(session.query,"classes")
        let a = try Archive(aar,limit: Data(contentsOf: jar).count+2)
        XCTAssertThrowsError(try a.nested(XCTUnwrap(a.entries.first { !$0.folder })))
    }

    func testNestedDepthAndCancellation() async throws {
        var data = Data([1,2])
        for _ in 0..<7 {
            data = try Data(contentsOf: package("nested.zip", files:["inner.zip":data]))
        }
        let url = temp.appendingPathComponent("nested.zip")
        var archive = try Archive(url)
        for _ in 0..<5 {
            archive = try archive.nested(XCTUnwrap(archive.entries.first { !$0.folder }))
        }
        XCTAssertThrowsError(try archive.nested(XCTUnwrap(archive.entries.first { !$0.folder })))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try Archive(url)
        }
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}
    }
}

extension PackLensTests {
    func testEmptyFoldersAndZeroByteFiles() throws {
        for ext in ["zip","tar.gz"] {
            let a = try Archive(package("empty."+ext, files: ["empty": Data()]))
            XCTAssertEqual(a.fileCount, 1)
            XCTAssertEqual(a.fileSize, 0)
            XCTAssertEqual(try a.export(a.entries, to: temp.appendingPathComponent(ext), metadata: false, conflict: .keep), 1)
        }
    }

    func testNestedUnityPackage() throws {
        let child = try fixture("Assets/demo.cs")
        let url = try package("sdk.zip",files:["folder/demo.unitypackage": try Data(contentsOf: child)])
        let parent = try Archive(url)
        let nested = try parent.nested(XCTUnwrap(parent.entries.first { !$0.folder }))
        XCTAssertEqual(nested.source, url)
        XCTAssertEqual(nested.entries.first?.path, "Assets/demo.cs")
        XCTAssertEqual(nested.read(try XCTUnwrap(nested.entries.first?.asset)), Data("test".utf8))
    }

    func testOrdinaryArchiveEntryLimitAndTraversal() throws {
        let seed = temp.appendingPathComponent("dir.tar")
        let child = temp.appendingPathComponent("dir")
        try fm.createDirectory(at: child, withIntermediateDirectories: false)
        let data = try tar(["--format","ustar","--uid","0","--gid","0","-cf","-","-C",temp.path,"dir"])
        var headers = Data(capacity: (Archive.maxEntries+3)*512)
        for _ in 0...Archive.maxEntries { headers.append(data.prefix(512)) }
        headers.append(Data(count: 1024))
        try headers.write(to:seed)
        XCTAssertThrowsError(try Archive(seed)) { XCTAssertTrue($0.localizedDescription.contains("条目"), $0.localizedDescription) }
        let url = try package("traversal.tar", files: ["file":Data()])
        _ = try tar(["-cf",url.path,"-s",",^dir,../dir,","-C",temp.path,"dir"])
        XCTAssertThrowsError(try Archive(url)) { XCTAssertTrue($0.localizedDescription.contains("路径")) }
    }
}

extension PackLensTests {
    func testJSONLinesArchivePreview() throws {
        let record = #"{"type":"message","payload":{"text":"中文\n\"[],{}\":\\\u0041","items":[{},true,null,1.20e+10]},"id":123456789012345678901}"#
        let raw = record + "\r\n \r\n  invalid {\r\n[1,2]\nfalse"
        let expected = #"""
        {
          "type": "message",
          "payload": {
            "text": "中文\n\"[],{}\":\\\u0041",
            "items": [
              {},
              true,
              null,
              1.20e+10
            ]
          },
          "id": 123456789012345678901
        }

          invalid {

        [
          1,
          2
        ]

        false
        """#
        let files = ["rollout.JSONL": Data(raw.utf8), "events.ndjson": Data(raw.utf8)]
        let archive = try Archive(package("sessions.zip", files: files))
        for item in archive.entries where !item.folder {
            let slice = try XCTUnwrap(item.asset)
            guard case .text(let original, let formatted, false) = Preview.load(archive, slice, name: item.name)
            else { return XCTFail(item.name) }
            XCTAssertEqual(original, raw)
            XCTAssertEqual(formatted, expected)
            XCTAssertEqual(archive.read(slice), files[item.name])
        }
        XCTAssertNil(DocumentPreview.jsonLines(" \ninvalid", truncated: false))
    }

    func testTruncatedJSONLines() throws {
        let first = #"{"event":"start"}"#
        let raw = first + "\n{\"long\":\"" + String(repeating: "中", count: 400_000) + "\"}"
        let archive = try Archive(package("logs.zip", files: ["log.jsonl": Data(raw.utf8)]))
        let item = try XCTUnwrap(archive.entries.first { !$0.folder })
        guard case .text(let original, let formatted, true) =
            Preview.load(archive, try XCTUnwrap(item.asset), name: item.name) else { return XCTFail() }
        XCTAssertEqual(formatted, "{\n  \"event\": \"start\"\n}")
        XCTAssertTrue(original.hasPrefix(first + "\n{\"long\":"))
        XCTAssertTrue((1048573...1048576).contains(original.utf8.count))
        XCTAssertNil(DocumentPreview.jsonLines(first, truncated: true))
        let deep = String(repeating: "[", count: 100) + String(repeating: "0,", count: 22000)
            + "0" + String(repeating: "]", count: 100)
        XCTAssertNil(DocumentPreview.jsonLines(deep, truncated: false))
    }

    @MainActor
    func testJSONTokenColors() {
        let raw = #"{"url":"https://example.org/\"false\"/123","count":-3.5e+2,"enabled":true,"empty":null}"#
        for language in ["json", "jsonl", "ndjson"] {
            let text = NSMutableAttributedString(string: raw)
            TextPane.highlight(text, language: language)
            func color(_ value: String) -> NSColor? {
                let index = (raw as NSString).range(of: value).location
                return text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
            }
            XCTAssertEqual(color("url"), .systemBlue)
            XCTAssertEqual(color("//"), .systemRed)
            XCTAssertEqual(color("false"), .systemRed)
            XCTAssertEqual(color("123"), .systemRed)
            XCTAssertEqual(color("count"), .systemBlue)
            XCTAssertEqual(color("e+2"), .systemOrange)
            XCTAssertEqual(color("true"), .systemPurple)
            XCTAssertEqual(color("null"), .systemTeal)
        }
    }
}

extension PackLensTests {
    @MainActor
    func testJSONLinesInBothViewers() async throws {
        _ = NSApplication.shared
        let record = #"{"type":"message","payload":{"text":"中文 https://example.org/a\n\"quote\"","id":42}}"#
        let raw = String(repeating: record + "\n", count: 3800)
        let url = try package("sessions.zip", files: ["rollout.jsonl": Data(raw.utf8)])
        let session = Session()
        session.load(url)
        await session.operation?.value
        XCTAssertNil(session.error)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 540),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func findText(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, !text.isFieldEditor { return text }
            for child in view.subviews {
                if let text = findText(child) { return text }
            }
            return nil
        }
        let hosts: [NSView] = [
            NSHostingView(rootView: Browser(session: session, open: {})),
            NSHostingView(rootView: QuickPreview(session: session.copyForWindow(), settings: AppSettings(),
                                                menu: nil, animated: false, anchor: .top))
        ]
        for host in hosts {
            window.contentView = host
            for _ in 0..<150 {
                window.layoutIfNeeded()
                if findText(host)?.string.hasPrefix("{\n") == true { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let text = try XCTUnwrap(findText(host))
            XCTAssertTrue(text.string.hasPrefix("{\n  \"type\": \"message\""))
            XCTAssertTrue(text.string.contains("}\n\n{\n"))
            XCTAssertTrue(text.usesFindBar)
            let last = (text.string as NSString).range(of: "中文", options: .backwards)
            XCTAssertNotEqual(last.location, NSNotFound)
            if last.location != NSNotFound { text.scrollRangeToVisible(last) }
        }
    }
}
