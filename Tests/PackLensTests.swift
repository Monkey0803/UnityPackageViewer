import SwiftUI
import XCTest
import AppKit
import Foundation

final class PackLensTests: XCTestCase {
    @MainActor
    func testBrowserShortcutMatching() {
        func match(_ key: String, _ flags: NSEvent.ModifierFlags) -> BrowserShortcut? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                             timestamp: 0, windowNumber: 0, context: nil, characters: key,
                             charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)
                .flatMap(BrowserShortcut.match)
        }
        XCTAssertEqual(Set(BrowserShortcut.allCases.map(\.symbols)).count, BrowserShortcut.allCases.count)
        XCTAssertEqual(BrowserShortcut.openInWindow.symbols, "⌘↩")
        XCTAssertEqual(BrowserShortcut.closeFile.symbols, "⌘W")
        XCTAssertEqual(match("\r", .command), .openInWindow)
        XCTAssertEqual(match("w", .command), .closeFile)
        XCTAssertEqual(match("F", [.shift, .command]), .search)
        XCTAssertEqual(match("f", .command), .find)
        XCTAssertEqual(match("f", [.option, .command]), .fullText)
        XCTAssertEqual(match("c", [.option, .command]), .copyPath)
        XCTAssertNil(match("c", .command))
        XCTAssertNil(match("w", []))
        XCTAssertNil(match("w", [.command, .control]))
        XCTAssertNil(match("w", [.command, .shift]))
    }

    @MainActor
    func testPopoverShortcutIsolation() async throws {
        var transferred: Session?
        let menu = MenuBar(settings: AppSettings()) { transferred = $0 }
        let window = NSWindow()
        let preview = menu.session
        menu.perform(.openInWindow, in: window)
        XCTAssertNil(transferred)
        let inner = try package("inner.zip", files: ["inside.txt": Data("test".utf8)])
        let outer = try package("outer.zip", files: ["inner.zip": try Data(contentsOf: inner)])
        preview.load(outer)
        menu.perform(.closeFile, in: window)
        XCTAssertTrue(menu.session === preview)
        await preview.operation?.value
        preview.selection = "inner.zip"
        menu.perform(.enter, in: window)
        await preview.operation?.value
        XCTAssertEqual(preview.parents.count, 1)
        preview.query = "inside"
        preview.selection = "inside.txt"
        menu.perform(.openInWindow, in: window)
        let main = try XCTUnwrap(transferred)
        XCTAssertFalse(main === preview)
        XCTAssertEqual(main.query, "inside")
        XCTAssertEqual(main.selection, "inside.txt")
        menu.perform(.back, in: window)
        XCTAssertTrue(preview.parents.isEmpty)
        menu.perform(.closeFile, in: window)
        XCTAssertNil(menu.session.source)
        XCTAssertEqual(main.parents.count, 1)
        XCTAssertEqual(main.selection, "inside.txt")
    }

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
        let data = try fixtureData("Manifest.axml")
        let apk = try Archive(package("test.apk", files: ["AndroidManifest.xml": data]))
        let overview = try PackageOverview(apk)
        XCTAssertEqual(overview.identifier, "org.example.packlens")
        XCTAssertEqual(overview.version, "1.2 (42)")
        XCTAssertTrue(overview.permissions.contains("android.permission.INTERNET"))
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
            "CFBundleIdentifier":"test.packlens", "CFBundleVersion":"3", "MinimumOSVersion":"16.0",
            "CFBundleExecutable": "Example"
        ], format: .binary, options: 0)
        let app = "Payload/Example.app/"
        let a = try Archive(package("test.ipa", files: [app+"Info.plist":info,
            app+"Frameworks/F.framework/F":Data(),app+"Frameworks/foo.dylib":Data(),
            app+"Example":Data(),app+"App.entitlements":info]))
        let nodes = a.analysis(for: try XCTUnwrap(a.entries.first { $0.name == "Info.plist" }))
        XCTAssertTrue(nodes.contains { $0.label.hasSuffix("test.packlens") })
        XCTAssertTrue(nodes.contains { $0.children?.count == 2 })
        XCTAssertTrue(nodes.contains { $0.target == app + "Example" })
        let links = nodes.flatMap { $0.children ?? [] }.compactMap(\.target)
        XCTAssertTrue(links.contains(app + "Frameworks/F.framework/F"))
        XCTAssertTrue(links.contains(app + "Frameworks/foo.dylib"))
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

    func testFinderPreviewRegistersAppArchiveTypes() throws {
        func plist(_ path: String) throws -> NSDictionary {
            try NSDictionary(contentsOf: sample.deletingLastPathComponent().appendingPathComponent(path),
                             error: ())
        }
        let types = try XCTUnwrap(try plist("Viewer/Info.plist")["CFBundleDocumentTypes"] as? [[String: Any]])
        let expected = types.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        let info = try XCTUnwrap(try plist("QuickLook/Info.plist")["NSExtension"] as? [String: Any])
        XCTAssertEqual(info["NSExtensionPointIdentifier"] as? String, "com.apple.quicklook.preview")
        let attributes = try XCTUnwrap(info["NSExtensionAttributes"] as? [String: Any])
        let supported = try XCTUnwrap(attributes["QLSupportedContentTypes"] as? [String])
        let installerTypes = Set(["com.apple.disk-image-udif", "com.apple.installer-package-archive"])
        XCTAssertTrue(installerTypes.isSubset(of: supported))
        XCTAssertEqual(Set(supported), Set(expected))
        XCTAssertTrue(supported.contains("local.unitypackageviewer.unitypackage"))
    }

    @MainActor
    func testPreviewSessionBudgetAppliesToNestedPackages() async throws {
        let jar = try package("classes.jar", files: ["demo/A.class": Data([1, 2, 3])])
        let bytes = try Data(contentsOf: jar)
        let aar = try package("demo.aar", files: ["classes.jar": bytes])
        let session = Session(limit: bytes.count)
        session.load(aar)
        await session.operation?.value
        XCTAssertEqual(session.archive?.remaining, 0)
        let nested = try XCTUnwrap(session.archive?.entries.first)
        XCTAssertTrue(ResourceListing.archives.includes(nested, query: ""))
        XCTAssertTrue(ResourceListing.files.includes(nested, query: ""))
        XCTAssertTrue(ResourceListing.tree.includes(nested, query: "CLASSES"))
        session.enter("classes.jar")
        await session.operation?.value
        XCTAssertNotNil(session.error)
        XCTAssertEqual(session.archive?.format, .aar)
        XCTAssertTrue(session.parents.isEmpty)
        XCTAssertNil(session.busy)
    }

    @MainActor
    func testNestedNavigation() async throws {
        let jar = try package("classes.jar",files:["demo/A.class":Data([1,2,3])])
        let aar = try package("demo.aar",files:["lib/classes.jar":try Data(contentsOf:jar)])
        let session = Session()
        session.load(aar)
        await session.operation?.value
        session.query = "classes"
        XCTAssertFalse(session.canGoBack)
        session.selection = "lib"
        XCTAssertNil(session.selectedArchivePath)
        session.expanded.insert("lib")
        session.selection = "lib/classes.jar"
        session.enter(try XCTUnwrap(session.selectedArchivePath))
        await session.operation?.value
        XCTAssertEqual(session.archive?.format,.jar)
        XCTAssertNil(session.selection)
        XCTAssertEqual(session.parents.count,1)
        let copy = session.copyForWindow()
        XCTAssertTrue(copy.archive === session.archive)
        XCTAssertEqual(copy.selection, session.selection)
        XCTAssertEqual(copy.expanded, session.expanded)
        copy.back(to: 0)
        XCTAssertEqual(copy.query, "classes")
        XCTAssertEqual(copy.selection, "lib/classes.jar")
        XCTAssertEqual(session.archive?.format, .jar)
        XCTAssertNil(session.selectedArchivePath)
        XCTAssertTrue(session.canGoBack)
        session.goBack()
        XCTAssertFalse(session.canGoBack)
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
    private func findText(_ view: NSView) -> NSTextView? {
        if let text = view as? NSTextView, !text.isFieldEditor { return text }
        for child in view.subviews {
            if let text = findText(child) { return text }
        }
        return nil
    }

    @MainActor
    func testCompactPreviewNotice() async throws {
        _ = NSApplication.shared
        let url = try package("shortcuts.zip", files: [
            "inner.zip": Data(repeating: 0, count: 180),
            "large.bin": Data(repeating: 0, count: 4097),
            "large.txt": Data(String(repeating: String(repeating: "a", count: 63) + "\n", count: 16_385).utf8)
        ])
        let session = Session()
        session.load(url)
        await session.operation?.value
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 540),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for path in ["inner.zip", "large.bin", "large.txt"] {
            session.reveal(path)
            let host = NSHostingView(rootView: QuickPreview(session: session, settings: AppSettings(),
                                                            menu: nil, animated: false, anchor: .top))
            host.sizingOptions = []
            window.contentView = host
            for _ in 0..<150 {
                window.layoutIfNeeded()
                if findText(host) != nil { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let text = try XCTUnwrap(findText(host))
            let scroll = try XCTUnwrap(text.enclosingScrollView)
            var overhead: CGFloat?
            for (appearance, height) in [(NSAppearance.Name.aqua, 540.0), (.darkAqua, 700.0)] {
                window.appearance = NSAppearance(named: appearance)
                window.setContentSize(NSSize(width: 820, height: height))
                await Task.yield()
                window.layoutIfNeeded()
                let chrome = host.bounds.height - scroll.bounds.height
                // Header, file details, compact notice and footer should stay fixed when resized.
                XCTAssertLessThan(chrome, 210, path)
                if let overhead { XCTAssertEqual(chrome, overhead, accuracy: 2, path) }
                overhead = chrome
                if path == "inner.zip" {
                    XCTAssertEqual(text.string.split(separator: "\n").count, 12)
                    XCTAssertLessThanOrEqual(text.frame.height, scroll.contentSize.height + 1)
                }
            }
        }
    }

    @MainActor
    func testJSONLinesInBothViewers() async throws {
        _ = NSApplication.shared
        let record = #"{"type":"message","payload":{"text":"中文 https://example.org/a\n\"quote\"","id":42}}"#
        let raw = String(repeating: record + "\n", count: 3800)
        let url = try package("sessions.zip", files: ["rollout.jsonl": Data(raw.utf8)])
        let session = Session()
        session.load(url)
        await session.operation?.value
        session.reveal("rollout.jsonl")
        XCTAssertNil(session.error)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 540),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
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
            let editor = try XCTUnwrap(text as? FoldingTextView)
            let full = text.string
            editor.toggleFold(1)
            XCTAssertTrue(text.string.hasPrefix("{ … }\n\n{\n"))
            editor.expandAllFolds()
            XCTAssertEqual(text.string, full)
            XCTAssertTrue(text.usesFindBar)
            let last = (text.string as NSString).range(of: "中文", options: .backwards)
            XCTAssertNotEqual(last.location, NSNotFound)
            if last.location != NSNotFound { text.scrollRangeToVisible(last) }
        }
    }
}

extension PackLensTests {
    func testCompareAndExportChanges() throws {
        var bytes = Data(repeating: 0, count: (1 << 20) + 1)
        let old = try Archive(package("before.zip", files: [
            "SDK/a.txt": Data("header\nold\nend".utf8), "old.txt": Data(), "data.bin": bytes, "keep": Data([77])]))
        bytes[1 << 20] = 1
        let new = try Archive(package("after.zip", files: [
            "SDK/a.txt": Data("header\nnew\nend".utf8), "new.txt": Data(), "data.bin": bytes, "keep": Data([77])]))
        let comparison = try PackageComparison(old: old, new: new)
        XCTAssertEqual(comparison.counts, [.added: 1, .removed: 1, .modified: 2, .unchanged: 1])
        let file = try XCTUnwrap(comparison.files.first { $0.id == "SDK/a.txt" })
        let diff = try comparison.difference(file, metadata: false)
        XCTAssertTrue(diff.contains("-    2        old"))
        XCTAssertTrue(diff.contains("+          2  new"))
        XCTAssertEqual(comparison.exports.map(\.path), ["SDK/a.txt","data.bin","new.txt"])
        let output = temp.appendingPathComponent("changes")
        XCTAssertEqual(try new.export(comparison.exports, to: output, metadata: false, conflict: .keep), 3)
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("data.bin")), bytes)
        XCTAssertFalse(fm.fileExists(atPath: output.appendingPathComponent("old.txt").path))
        XCTAssertFalse(fm.fileExists(atPath: output.appendingPathComponent("keep").path))
        let reverse = try PackageComparison(old: new, new: old)
        XCTAssertEqual(reverse.files.first { $0.id == "old.txt" }?.kind, .added)
        XCTAssertEqual(reverse.files.first { $0.id == "new.txt" }?.kind, .removed)
        let same = try PackageComparison(old: old, new: old)
        XCTAssertTrue(same.exports.isEmpty)
        XCTAssertEqual(same.counts[.unchanged], old.fileCount)
    }

    func testCompareUnityMetadataAndProtection() throws {
        let old = try Archive(fixture("Assets/文件.cs"))
        let dir = temp.appendingPathComponent("input/0123456789abcdef0123456789abcdef")
        try Data("guid: new".utf8).write(to: dir.appendingPathComponent("asset.meta"))
        let new = try Archive(fixture("Assets/文件.cs"))
        let comparison = try PackageComparison(old: old, new: new)
        let file = try XCTUnwrap(comparison.files.first)
        XCTAssertEqual(file.kind, .modified)
        XCTAssertFalse(file.assetChanged)
        XCTAssertTrue(file.metaChanged)
        let change = try XCTUnwrap(AnalysisReport(comparison: comparison).comparison?.files.first)
        XCTAssertTrue(change.metaChanged)
        XCTAssertFalse(change.assetChanged)
        XCTAssertEqual(change.deltaBytes, 0)
        XCTAssertTrue(try comparison.difference(file, metadata: true).contains("guid: new"))
        let archive = try Archive(package("test.zip", files: ["package.unitypackage": Data([1])]))
        let original = try Data(contentsOf: old.source)
        XCTAssertThrowsError(try archive.export(archive.entries.filter { !$0.folder }, to: temp,
            metadata: false, conflict: .replace, protectedSource: old.source))
        XCTAssertEqual(try Data(contentsOf: old.source), original)
    }

    @MainActor
    func testComparisonDropAndNestedSession() async throws {
        let jar1 = try package("first.jar", files: ["A.class": Data([0,1])])
        let jar2 = try package("second.jar", files: ["A.class": Data([0,2])])
        let a = try package("old.aar", files: ["classes.jar": Data(contentsOf: jar1)])
        let b = try package("new.aar", files: ["classes.jar": Data(contentsOf: jar2)])
        let session = Session()
        session.load(a)
        await session.operation?.value
        let original = session.archive
        session.query = "classes"
        session.receive([NSItemProvider(object: a as NSURL), NSItemProvider(object: b as NSURL)])
        for _ in 0..<150 where session.comparison == nil && session.error == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(session.error)
        let pair = try XCTUnwrap(session.comparison)
        XCTAssertEqual(pair.old.source.lastPathComponent, "old.aar")
        XCTAssertEqual(pair.new.source.lastPathComponent, "new.aar")
        let file = try XCTUnwrap(pair.files.first)
        XCTAssertTrue(file.canEnter)
        XCTAssertFalse(session.canGoBack)
        XCTAssertNil(session.selectedArchivePath)
        session.enterComparison(file)
        await session.operation?.value
        let nested = try XCTUnwrap(session.comparison)
        XCTAssertEqual(session.comparisons.count, 2)
        let binary = try XCTUnwrap(nested.files.first)
        XCTAssertEqual(binary.kind, .modified)
        XCTAssertThrowsError(try nested.difference(binary, metadata: false))
        session.compare(a, temp.appendingPathComponent("bad.zip"))
        await session.operation?.value
        XCTAssertNotNil(session.error)
        XCTAssertTrue(session.comparison?.new === nested.new)
        session.compare(a,b)
        session.operation?.cancel()
        await session.operation?.value
        XCTAssertTrue(session.comparison?.new === nested.new)
        XCTAssertTrue(session.canGoBack)
        session.goBack()
        XCTAssertFalse(session.canGoBack)
        XCTAssertTrue(session.comparison?.new === pair.new)
        session.comparisons.removeAll()
        XCTAssertTrue(session.archive === original)
        XCTAssertEqual(session.query, "classes")
    }

    func testBoundedLineDifference() throws {
        let insert = try LineDifference.render([], ["新增"])
        XCTAssertTrue(insert.hasPrefix("+"))
        XCTAssertTrue(try LineDifference.render(["删除"], []).hasPrefix("-"))
        let many = [Substring](repeating: "one", count: 3000)
        XCTAssertThrowsError(try LineDifference.render(many, [Substring](repeating: "two", count: 3000)))
        XCTAssertTrue(try LineDifference.render(many + ["last"], many + ["end"]).contains("3001"))
    }
}

extension PackLensTests {
    @MainActor
    func testJSONTreeSearchCopyAndExpansion() throws {
        let raw = #"{"payload":[{"ID":123456789012345678901,"ID":1.20e+10,"na\u006de":"a\n\"b"}],"empty":{},"flag":false,"other":null}"#
        let root = try JSONTree.parse(raw, lines: false, truncated: false)
        XCTAssertEqual(root.copyValue, raw)
        let nodes = try XCTUnwrap(root.children)
        XCTAssertEqual(nodes.map(\.key), ["payload", "empty", "flag", "other"])
        XCTAssertEqual(nodes.map(\.type), ["Array", "Object", "Boolean", "Null"])
        XCTAssertEqual(nodes[1].copyValue, "{}")
        XCTAssertEqual(nodes[2].copyValue, "false")
        XCTAssertEqual(nodes[3].copyValue, "null")
        let ids = root.fieldMatches("id")
        XCTAssertEqual(ids.compactMap { $0.last?.copyValue }, ["123456789012345678901", "1.20e+10"])
        XCTAssertEqual(root.fieldMatches("name").first?.last?.copyValue, "a\n\"b")
        XCTAssertTrue(root.fieldMatches("missing").isEmpty)
        let outline = PropertyOutline(frame: NSRect(x: 0, y: 0, width: 640, height: 300))
        let match = try XCTUnwrap(ids.last)
        outline.display(root, match: match)
        XCTAssertTrue(outline.isItemExpanded(nodes[0]))
        XCTAssertTrue(outline.item(atRow: outline.selectedRow) as? PropertyNode === match.last)
        outline.collapseItem(nodes[0])
        outline.display(root, match: match)
        XCTAssertFalse(outline.isItemExpanded(nodes[0]))
    }

    func testJSONLinesTreePreservesPhysicalLinesAndInvalidRecords() throws {
        let raw = "\r\n{\"id\":1}\r\nbad line\n   \n[true,{\"ID\":2}]\n{\"unfinished\":"
        let tree = try JSONTree.parse(raw, lines: true, truncated: true)
        let records = try XCTUnwrap(tree.children)
        XCTAssertEqual(records.map(\.key), ["第 2 行", "第 3 行", "第 5 行"])
        XCTAssertEqual(records[1].type, "无效 JSON")
        XCTAssertEqual(records[1].copyValue, "bad line")
        XCTAssertEqual(records[2].copyValue, #"[true,{"ID":2}]"#)
        XCTAssertEqual(tree.fieldMatches("id").compactMap { $0.last?.value }, ["1", "2"])
        XCTAssertFalse(tree.copyValue.contains("unfinished"))
        XCTAssertThrowsError(try JSONTree.parse("bad", lines: false, truncated: false))
        XCTAssertThrowsError(try JSONTree.parse("{}", lines: false, truncated: true))
        XCTAssertThrowsError(try JSONTree.parse("[" + String(repeating: "0,", count: 50_000) + "1]",
                                                lines: false, truncated: false))
    }

    @MainActor
    func testFilePromiseWritesExactBytesWithoutOverwriting() throws {
        let bytes = Data(repeating: 0xAB, count: (1 << 20) + 17)
        let archive = try Archive(package("drag.zip", files: ["dir/example.bin": bytes]))
        let item = try XCTUnwrap(archive.entries.first { !$0.folder })
        let promise = ResourcePromise(archive: archive, name: item.name, slice: try XCTUnwrap(item.asset))
        let provider = NSFilePromiseProvider(fileType: "public.data", delegate: promise)
        XCTAssertEqual(promise.filePromiseProvider(provider, fileNameForType: "public.data"), "example.bin")
        let target = temp.appendingPathComponent("example 2.bin")
        var results = [Bool]()
        for _ in 0..<2 {
            promise.filePromiseProvider(provider, writePromiseTo: target) { results.append($0 == nil) }
        }
        XCTAssertEqual(results, [true, false])
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        XCTAssertFalse(fm.fileExists(atPath: temp.appendingPathComponent("example.bin").path))
    }
}

extension PackLensTests {
    private func tool(_ name: String, _ args: [String], input: String = "") throws {
        let process = Process()
        process.currentDirectoryURL = temp
        process.executableURL = URL(fileURLWithPath: "/usr/bin/" + name)
        process.arguments = args
        let pipe = Pipe()
        process.standardInput = pipe
        try process.run()
        try pipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try pipe.fileHandleForWriting.close()
        process.waitUntilExit()
        if process.terminationStatus != 0 { throw ViewerError("样本创建失败：\(name)") }
    }

    private func component(_ name: String) throws -> URL {
        let root = temp.appendingPathComponent("root")
        let scripts = temp.appendingPathComponent("hooks")
        for dir in [root, scripts] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        try Data(name.utf8).write(to: root.appendingPathComponent("demo.txt"))
        let script = scripts.appendingPathComponent("postinstall")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: script)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try tool("pkgbuild", ["--root", "root", "--scripts", "hooks", "--identifier", "test." + name, name + ".pkg"])
        return temp.appendingPathComponent(name + ".pkg")
    }

    func testInstallerComponents() throws {
        let first = try Archive(component("first"))
        let second = try Archive(component("second"))
        XCTAssertTrue(PackageDrop.accepts(first.source))
        XCTAssertEqual(first.unexpandedCount, 0)
        for path in ["PackageInfo", "Bom", "Payload/demo.txt", "Scripts/postinstall"] {
            XCTAssertNotNil(first.selection(path).first?.asset, path)
        }
        XCTAssertEqual(try PackageComparison(old: first, new: second).files.first {
            $0.id == "Payload/demo.txt"
        }?.kind, .modified)
        XCTAssertThrowsError(try Archive(first.source, limit: 32))
        try tool("productbuild", ["--package", "first.pkg", "--package", "second.pkg", "combined.pkg"])
        let combined = try Archive(temp.appendingPathComponent("combined.pkg"))
        XCTAssertNotNil(combined.selection("Distribution").first?.asset)
        for name in ["first", "second"] {
            let slice = try XCTUnwrap(combined.selection(name + ".pkg/Payload/demo.txt").first?.asset)
            XCTAssertEqual(combined.read(slice), Data(name.utf8))
        }
        let out = temp.appendingPathComponent("out")
        XCTAssertEqual(try first.export(first.selection("Scripts"), to: out, metadata: false, conflict: .keep), 1)
        XCTAssertFalse(fm.isExecutableFile(atPath: out.appendingPathComponent("Scripts/postinstall").path))
    }

    func testInstallerXZAndTraversal() throws {
        try Data("value".utf8).write(to: temp.appendingPathComponent("example"))
        try tool("tar", ["--format", "cpio", "-cJf", "Payload", "example"])
        try tool("xar", ["-cf", "xz.pkg", "Payload"])
        let archive = try Archive(temp.appendingPathComponent("xz.pkg"))
        XCTAssertNotNil(archive.selection("Payload/example").first?.asset)
        try tool("tar", ["--format", "cpio", "-czf", "Payload", "-s", ",^example$,../outside,", "example"])
        try tool("xar", ["-cf", "bad.pkg", "Payload"])
        XCTAssertThrowsError(try Archive(temp.appendingPathComponent("bad.pkg"))) {
            XCTAssertTrue($0.localizedDescription.contains("路径"))
        }
    }

    func testInstallerFallbackAndInvalidContainers() throws {
        let raw = Data("pbzx unsupported".utf8)
        try raw.write(to: temp.appendingPathComponent("Payload"))
        try Data("info".utf8).write(to: temp.appendingPathComponent("PackageInfo"))
        try tool("xar", ["-cf", "raw.pkg", "Payload", "PackageInfo"])
        let archive = try Archive(temp.appendingPathComponent("raw.pkg"))
        XCTAssertEqual(archive.unexpandedCount, 1)
        XCTAssertEqual(archive.read(try XCTUnwrap(archive.selection("Payload").first?.asset)), raw)
        XCTAssertNotNil(archive.selection("PackageInfo").first?.asset)
        for ext in ["PKG", "DMG"] {
            let file = temp.appendingPathComponent("invalid." + ext)
            try raw.write(to: file)
            XCTAssertTrue(PackageDrop.accepts(file))
            XCTAssertThrowsError(try Archive(file))
        }
    }

    @MainActor
    func testDiskImageNavigationAndCleanup() async throws {
        let dir = temp.appendingPathComponent("image")
        let contents = dir.appendingPathComponent("Demo.app/Contents")
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": "Demo"],
                                                       format: .binary, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        try fm.createSymbolicLink(atPath: dir.appendingPathComponent("Applications").path,
                                  withDestinationPath: "/Applications")
        try fm.copyItem(at: component("demo"), to: dir.appendingPathComponent("demo.pkg"))
        let args = ["create", "-srcfolder", "image", "-fs", "HFS+", "-volname", "PackLensTest"]
        try tool("hdiutil", args + ["test.dmg"])
        let url = temp.appendingPathComponent("test.dmg")
        func mounts() throws -> Set<String> {
            Set(try fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path).filter { $0.hasPrefix(DiskImageReader.mountPrefix) })
        }
        let before = try mounts()
        let summary = try DiskImageSummary.load(url)
        XCTAssertNil(summary.notice)
        XCTAssertTrue(summary.partitions.contains { $0.name.contains("Apple_HFS") })
        XCTAssertGreaterThan(try XCTUnwrap(summary.capacity), 0)
        XCTAssertTrue(summary.compression.contains("zlib"))
        XCTAssertEqual(try mounts(), before)
        let session = Session()
        session.load(url)
        await session.operation?.value
        XCTAssertNil(session.error)
        let archive = try XCTUnwrap(session.archive)
        XCTAssertNil(session.selection)
        XCTAssertEqual(try PackageOverview(archive).name, "Demo")
        XCTAssertGreaterThan(archive.skippedCount, 0)
        let slice = try XCTUnwrap(archive.selection("Demo.app/Contents/Info.plist").first?.asset)
        guard case .plist = Preview.load(archive, slice, name: "Info.plist") else { return XCTFail() }
        XCTAssertTrue(archive.selection("Applications").isEmpty)
        XCTAssertEqual(try mounts(), before)
        session.query = "demo.pkg"
        session.selection = "demo.pkg"
        session.enter(try XCTUnwrap(session.selectedArchivePath))
        await session.operation?.value
        XCTAssertNotNil(session.archive?.selection("Payload/demo.txt").first?.asset)
        session.goBack()
        XCTAssertEqual(session.query, "demo.pkg")
        XCTAssertEqual(session.selection, "demo.pkg")
        XCTAssertThrowsError(try Archive(url, limit: 1))
        XCTAssertEqual(try mounts(), before)
        let task = Task.detached { try Archive(url) }
        for _ in 0..<100 {
            if try mounts() != before { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("读取应取消") } catch is CancellationError {}
        XCTAssertEqual(try mounts(), before)
        try tool("hdiutil", args + ["-encryption", "AES-128", "-stdinpass", "encrypted.dmg"], input: "test-password\n")
        let encrypted = try DiskImageSummary.load(temp.appendingPathComponent("encrypted.dmg"))
        XCTAssertTrue(encrypted.notice?.contains("加密") == true)
        XCTAssertNil(encrypted.capacity)
        XCTAssertThrowsError(try Archive(temp.appendingPathComponent("encrypted.dmg"))) {
            XCTAssertTrue($0.localizedDescription.contains("加密"))
        }
        XCTAssertEqual(try mounts(), before)
    }
}

extension PackLensTests {
    func testQuickLookImageMetadataBounds() throws {
        let url = temp.appendingPathComponent("invalid.dmg")
        try Data("short".utf8).write(to: url)
        let short = try DiskImageSummary.load(url)
        XCTAssertEqual(short.fileSize, 5)
        XCTAssertNotNil(short.notice)
        var trailer = Data(count: 512)
        trailer.replaceSubrange(0..<4, with: "koly".utf8)
        trailer[10] = 2
        func set(_ offset: Int, _ value: UInt64) {
            withUnsafeBytes(of: value.bigEndian) { trailer.replaceSubrange(offset..<(offset + 8), with: $0) }
        }
        set(492, 1024)
        set(216, .max)
        set(224, 512)
        try trailer.write(to: url)
        let invalid = try DiskImageSummary.load(url)
        XCTAssertEqual(invalid.capacity, 512 << 10)
        XCTAssertNotNil(invalid.notice)
        set(216, 0)
        set(224, 9 << 20)
        let file = try FileHandle(forWritingTo: url)
        try file.seek(toOffset: 9 << 20)
        try file.write(contentsOf: trailer)
        try file.close()
        XCTAssertTrue(try DiskImageSummary.load(url).notice?.contains("8 MiB") == true)
        set(492, .max)
        try trailer.write(to: url)
        XCTAssertNil(try DiskImageSummary.load(url).capacity)
    }

    @MainActor
    func testQuickLookNestedInstallerSelection() async throws {
        let pkg = try component("nested")
        let outer = try package("installer.zip", files: ["nested.pkg": Data(contentsOf: pkg)])
        let session = Session(limit: 1 << 30)
        session.load(outer)
        await session.operation?.value
        session.enter("nested.pkg")
        await session.operation?.value
        XCTAssertNil(session.selection)
        XCTAssertNotNil(session.archive?.selection("Scripts/postinstall").first?.asset)
        XCTAssertNotNil(session.archive?.selection("Payload/demo.txt").first?.asset)
        try tool("productbuild", ["--package", "nested.pkg", "product.pkg"])
        session.load(temp.appendingPathComponent("product.pkg"))
        await session.operation?.value
        XCTAssertNil(session.selection)
    }
}

extension PackLensTests {
    private func makeCertificate(_ name: String = "demo") throws -> Data {
        try tool("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "14",
                             "-subj", "/O=PackLens Tests/CN=" + name, "-keyout", name + ".key", "-out", name + ".pem"])
        try tool("openssl", ["x509", "-in", name + ".pem", "-outform", "DER", "-out", name + ".cer"])
        return try Data(contentsOf: temp.appendingPathComponent(name + ".cer"))
    }

    private func signedProfile(_ bytes: Data, name: String) throws -> URL {
        try bytes.write(to: temp.appendingPathComponent("body"))
        try tool("openssl", ["smime", "-sign", "-binary", "-nodetach", "-in", "body", "-signer", "demo.pem",
                             "-inkey", "demo.key", "-outform", "DER", "-out", name])
        return temp.appendingPathComponent(name)
    }

    func testSigningDatesAndLimits() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for (seconds, status) in [(0.0, SigningValidity.Status.expired), (-1, .expired),
                                  (30 * 86400, .soon), (30 * 86400 + 1, .valid)] {
            XCTAssertEqual(SigningValidity(start: nil, end: now.addingTimeInterval(seconds)).status(at: now), status)
        }
        XCTAssertEqual(SigningValidity(start: now.addingTimeInterval(1), end: nil).status(at: now), .pending)
        XCTAssertNil(SigningValidity(start: nil, end: nil).status(at: now))
        XCTAssertThrowsError(try SigningDocument.parse(Data("invalid".utf8), name: "broken.cer"))
        XCTAssertThrowsError(try SigningDocument.parse(Data(count: SigningDocument.limit + 1), name: "large.pem"))
        for ext in SigningDocument.extensions {
            let url = temp.appendingPathComponent("TEST." + ext.uppercased())
            XCTAssertTrue(PackageDrop.accepts(url))
            XCTAssertNil(ArchiveFormat.detect(url.lastPathComponent))
        }
        XCTAssertFalse(PackageDrop.accepts(temp.appendingPathComponent("key.p12")))
    }

    func testCertificateFormatsAndPrivateKeyProtection() throws {
        let der = try makeCertificate()
        _ = try makeCertificate("other")
        let one = try SigningDocument.parse(der, name: "sample.crt")
        let cert = try XCTUnwrap(one.certificates.first)
        XCTAssertTrue(cert.fields.contains { $0.value == "PackLens Tests" })
        XCTAssertTrue(cert.fields.contains { $0.value.contains("2048") })
        XCTAssertEqual(cert.sha256.count, 95)
        XCTAssertEqual(cert.validity.status(at: Date()), .soon)
        let key = try Data(contentsOf: temp.appendingPathComponent("demo.key"))
        let pem = try Data(contentsOf: temp.appendingPathComponent("demo.pem"))
        let other = try Data(contentsOf: temp.appendingPathComponent("other.pem"))
        XCTAssertThrowsError(try SigningDocument.parse(key, name: "key.pem"))
        let mixed = try SigningDocument.parse(key + pem + other, name: "mixed.pem")
        XCTAssertTrue(mixed.skippedKey)
        XCTAssertEqual(mixed.certificates.count, 2)
        XCTAssertFalse(mixed.certificates.contains { $0.pem.contains("PRIVATE KEY") })
        XCTAssertEqual(mixed.certificates.first?.sha256, cert.sha256)
        try tool("openssl", ["crl2pkcs7", "-nocrl", "-certfile", "demo.pem", "-certfile", "other.pem",
                             "-outform", "DER", "-out", "collection.p7b"])
        let collection = try SigningDocument.load(temp.appendingPathComponent("collection.p7b"))
        XCTAssertEqual(collection.certificates.count, 2)
        XCTAssertNil(collection.profile)
        let old = try Archive(package("old.zip", files: ["mix.pem": key + pem]))
        let new = try Archive(package("new.zip", files: ["mix.pem": other]))
        let comparison = try PackageComparison(old: old, new: new)
        let file = try XCTUnwrap(comparison.files.first)
        XCTAssertThrowsError(try comparison.difference(file, metadata: false))
        let slice = try XCTUnwrap(file.old?.asset)
        guard case .signing(let preview) = Preview.load(old, slice, name: "mix.pem") else { return XCTFail() }
        XCTAssertEqual(preview.certificates.count, 1)
        guard case .restricted = Preview.load(old, slice, name: "key.txt") else { return XCTFail() }
    }

    @MainActor
    func testSigningProfilesAndSessionTransfer() async throws {
        let der = try makeCertificate()
        let session = Session()
        for type in ["debug", "release"] {
            var profile: [String: Any] = [
                "type": type, "bundle-info": ["bundle-name": "org.example.demo", "app-identifier": "example"],
                "validity": ["not-before": 1700000000, "not-after": 1900000000000],
                "permissions": ["restricted-permissions": ["test.permission"]], "acls": ["allowed-acls": ["test.acl"]]
            ]
            if type == "debug" { profile["debug-info"] = ["device-ids": ["DEMO-ID"]] }
            let url = try signedProfile(JSONSerialization.data(withJSONObject: profile), name: type + ".p7b")
            session.load(url)
            await session.operation?.value
            XCTAssertNil(session.error)
            let doc = try XCTUnwrap(session.signing?.document)
            let info = try XCTUnwrap(doc.profile)
            XCTAssertEqual(info.devices.count, type == "debug" ? 1 : 0)
            XCTAssertEqual(info.permissions.count, 2)
            XCTAssertEqual(info.validity.end?.timeIntervalSince1970, 1900000000)
            XCTAssertEqual(session.copyForWindow().signing?.document.id, doc.id)
            XCTAssertNil(session.archive)
            guard case .json = info.source else { return XCTFail() }
        }
        let apple: [String: Any] = [
            "Name": "Demo", "TeamIdentifier": ["TEAM"], "ProvisionsAllDevices": true,
            "DeveloperCertificates": [der], "ExpirationDate": Date(timeIntervalSince1970: 1900000000),
            "Entitlements": ["application-identifier": "TEAM.org.example.demo", "get-task-allow": false]
        ]
        let bytes = try PropertyListSerialization.data(fromPropertyList: apple, format: .binary, options: 0)
        let url = try signedProfile(bytes, name: "Mac.provisionprofile")
        let doc = try SigningDocument.load(url)
        XCTAssertEqual(doc.certificates.count, 1)
        XCTAssertTrue(doc.profile?.fields.contains { $0.value == "org.example.demo" } == true)
        guard case .plist = doc.profile?.source else { return XCTFail() }
        let path = "Payload/Demo.app/embedded.mobileprovision"
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleDisplayName": "示例", "CFBundleIdentifier": "org.example.demo",
            "CFBundleExecutable": "Demo", "CFBundleShortVersionString": "1.0", "CFBundleVersion": "30",
            "NSCameraUsageDescription": "扫描二维码"
        ], format: .binary, options: 0)
        session.load(try package("signed.ipa", files: [
            path: Data(contentsOf: url), "Payload/Demo.app/Info.plist": plist,
            "Payload/Demo.app/Demo": Data(contentsOf: URL(fileURLWithPath: "/bin/ls"))
        ]))
        await session.operation?.value
        XCTAssertNil(session.signing)
        let archive = try XCTUnwrap(session.archive)
        let summary = try PackageOverview(archive)
        XCTAssertEqual(summary.name, "示例")
        XCTAssertEqual(summary.identifier, "org.example.demo")
        XCTAssertEqual(summary.version, "1.0 (30)")
        XCTAssertTrue(summary.architectures.contains { $0.hasPrefix("arm64") })
        XCTAssertTrue(summary.signatures.contains { $0.value == "TEAM" })
        XCTAssertTrue(summary.permissions.contains("NSCameraUsageDescription · 扫描二维码"))
        XCTAssertTrue(summary.permissions.contains("描述文件 · get-task-allow"))
        let slice = try XCTUnwrap(archive.selection(path).first?.asset)
        guard case .signing(let nested) = Preview.load(archive, slice, name: path) else { return XCTFail() }
        XCTAssertEqual(nested.profile?.kind, "Apple Profile")
    }
}

extension PackLensTests {
    @MainActor
    func testComparisonSurvivesFailedOrCancelledReplacement() async throws {
        let url = try package("base.zip", files: ["a": Data([1])])
        let session = Session()
        session.compare(url, url)
        await session.operation?.value
        let level = try XCTUnwrap(session.comparisons.last)
        session.load(temp.appendingPathComponent("missing.zip"))
        await session.operation?.value
        XCTAssertNotNil(session.error)
        XCTAssertTrue(level === session.comparisons.last)
        session.load(url)
        session.operation?.cancel()
        await session.operation?.value
        XCTAssertTrue(level === session.comparisons.last)
        session.load(url)
        await session.operation?.value
        XCTAssertTrue(session.comparisons.isEmpty)
    }

    func testRepeatedLargeArchiveRelease() throws {
        let path = String(repeating: "folder/", count: 110) + "large.bin"
        let url = try fixture(path, asset: Data(count: 128 << 20))
        for _ in 0..<3 {
            weak var released: Archive?
            try autoreleasepool {
                let archive = try Archive(url)
                released = archive
                XCTAssertEqual(archive.fileSize, 128 << 20)
                XCTAssertEqual(Node.tree(archive.entries).first?.name, "folder")
            }
            XCTAssertNil(released)
        }
    }
}

extension PackLensTests {
    func testCaseDistinctAndroidResources() throws {
        let url = temp.appendingPathComponent("case.apk")
        for path in ["a.png", "A.png"] {
            let dir = temp.appendingPathComponent(path + UUID().uuidString)
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            try Data(path.utf8).write(to: dir.appendingPathComponent(path))
            let zip = Process()
            zip.currentDirectoryURL = dir
            zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            zip.arguments = ["-q", url.path, path]
            try zip.run()
            zip.waitUntilExit()
            XCTAssertEqual(zip.terminationStatus, 0)
        }
        let a = try Archive(url)
        XCTAssertEqual(a.entries.map(\.path), ["A.png", "a.png"])
        XCTAssertEqual(try a.export(a.entries, to: temp, metadata: false, conflict: .keep), 2)
        XCTAssertEqual(try Data(contentsOf: temp.appendingPathComponent("a 2.png")), Data("a.png".utf8))
        XCTAssertThrowsError(try a.export(a.entries, to: temp, metadata: false, conflict: .replace))
    }
}

extension PackLensTests {
    func testInterruptedReadRecovery() throws {
        let root = temp.resolvingSymlinksInPath()
        let abandoned = root.appendingPathComponent("PackLens-cache-999999-\(UUID())")
        let active = root.appendingPathComponent(Archive.temporaryURL().lastPathComponent)
        let other = root.appendingPathComponent("PackLens-cache-999999-other")
        for url in [abandoned, active, other] { try Data([1]).write(to: url) }
        let mount = root.appendingPathComponent("PackLens-DMG-999999-\(UUID())")
        try fm.createDirectory(at: mount, withIntermediateDirectories: false)
        try tool("hdiutil", ["create", "-srcfolder", active.path, "-fs", "HFS+", "recovery.dmg"])
        try tool("hdiutil", ["attach", "-readonly", "-nobrowse", "-mountpoint", mount.path, "recovery.dmg"])
        defer {
            if fm.fileExists(atPath: mount.path) { try? tool("hdiutil", ["detach", mount.path]) }
        }
        DiskImageReader.recoverInterruptedReads(in: root)
        XCTAssertFalse(fm.fileExists(atPath: abandoned.path))
        XCTAssertFalse(fm.fileExists(atPath: mount.path))
        XCTAssertTrue(fm.fileExists(atPath: active.path))
        XCTAssertTrue(fm.fileExists(atPath: other.path))
    }
}

extension PackLensTests {
    func testSizeBreakdownAndDuplicateSavings() throws {
        let data = Data(repeating: 4, count: (1 << 20) + 5)
        var different = data
        different[different.count - 1] = 5
        let archive = try Archive(package("sizes.zip", files: [
            "a/x.PNG": data, "a/y.png": data, "b/x.png": different, "z": data,
            "ab/zero": Data(), "a/zero": Data()
        ]))
        let root = try SizeReport.build(.directory, archive: archive)
        XCTAssertEqual(root.total, archive.fileSize)
        XCTAssertEqual(root.rows.first?.id, "a")
        XCTAssertEqual(root.rows.first?.count, 3)
        XCTAssertEqual(root.rows.first?.bytes, data.count * 2)
        let folder = try SizeReport.build(.directory, archive: archive, directory: "a")
        XCTAssertEqual(folder.rows.map(\.id), ["a/x.PNG", "a/y.png", "a/zero"])
        let types = try SizeReport.build(.types, archive: archive)
        XCTAssertEqual(types.rows.map(\.count), [3, 3])
        XCTAssertEqual(types.rows.first?.id, ".png")
        let copies = try SizeReport.build(.duplicates, archive: archive)
        XCTAssertEqual(copies.rows.count, 1)
        XCTAssertEqual(copies.rows.first?.paths, ["a/x.PNG", "a/y.png", "z"])
        XCTAssertEqual(copies.total, data.count * 2)
    }

    func testLargestFilesAndMapArea() throws {
        let files = Dictionary(uniqueKeysWithValues: (0...105).map { ("file-\($0)", Data(count: $0)) })
        let archive = try Archive(package("top.zip", files: files))
        let top = try SizeReport.build(.largest, archive: archive)
        XCTAssertEqual(top.total, archive.fileSize)
        XCTAssertEqual(top.rows.count, 100)
        XCTAssertEqual(top.rows.first?.bytes, 105)
        XCTAssertEqual(top.rows.last?.bytes, 6)
        let bounds = CGRect(x: 0, y: 0, width: 500, height: 200)
        let frames = SizeMap.layout([7, 2, 1, 0], in: bounds)
        for (index, frame) in frames.enumerated() {
            XCTAssertEqual(frame.width * frame.height, [70000, 20000, 10000, 0][index], accuracy: 0.01)
            for other in frames.prefix(index) { XCTAssertEqual(frame.intersection(other).width * frame.intersection(other).height, 0) }
        }
        XCTAssertEqual(SizeMap.layout([0], in: bounds), [.zero])
    }

    @MainActor
    func testSizeChangesAndSelection() throws {
        let old = try Archive(package("v1.zip", files: ["grow": Data(count: 1), "removed": Data(count: 8), "same": Data()]))
        let new = try Archive(package("v2.zip", files: ["grow": Data(count: 4), "added": Data(count: 2), "same": Data()]))
        let comparison = try PackageComparison(old: old, new: new)
        let changes = try SizeReport.build(.changes, archive: new, comparison: comparison)
        XCTAssertEqual(changes.rows.map(\.bytes), [-8, 3, 2])
        XCTAssertEqual(changes.total, -3)
        let level = ComparisonLevel(comparison)
        level.query = "other"
        level.reveal("same")
        XCTAssertEqual(level.filter, .unchanged)
        XCTAssertTrue(level.query.isEmpty)
        level.reveal("removed")
        XCTAssertNil(level.filter)
        XCTAssertEqual(level.selection, "removed")
    }
}

extension PackLensTests {
    func testFullTextSearchFiltersAndPrivacy() throws {
        let text = "header\r\n😀 foo.bar FOO.bar\rfooXbar\n"
        let archive = try Archive(package("search.zip", files: [
            "src/test.Swift": Data(text.utf8), "config.json": Data("foo.bar".utf8),
            "binary.bin": Data([0]) + Data(text.utf8), "wrong.txt": Data([255]) + Data(text.utf8),
            "private.txt": Data((text + "-----BEGIN PRIVATE KEY-----").utf8),
            "certificate.pem": Data(text.utf8), "nested.zip": Data(text.utf8)
        ]))
        let query = PackageSearch(query: "foo.bar")
        let all = try query.run(in: archive)
        XCTAssertEqual(all.hits.map(\.line), [1, 2, 2])
        XCTAssertEqual(all.hits.map(\.path), ["config.json", "src/test.Swift", "src/test.Swift"])
        var filtered = PackageSearch(query: "foo.bar", extensions: "*.swift，.cs txt", caseSensitive: true)
        XCTAssertEqual(try filtered.run(in: archive).hits.count, 1)
        filtered.regex = true
        filtered.query = #"^foo[A-Z]bar$"#
        let match = try XCTUnwrap(filtered.run(in: archive).hits.first)
        XCTAssertEqual(match.line, 3)
        let context = try match.context(in: archive)
        XCTAssertEqual((context.text as NSString).substring(with: context.selection), "fooXbar")
        XCTAssertThrowsError(try PackageSearch(query: "[", regex: true).run(in: archive))
        XCTAssertTrue(try PackageSearch(query: "^", regex: true).run(in: archive).hits.isEmpty)
    }

    func testFullTextSearchPastPreviewAndResultCap() throws {
        let input = String(repeating: "one two three four\n", count: 60000) + "😀 命中目标\n"
        let archive = try Archive(package("large.zip", files: ["logs.txt": Data(input.utf8)]))
        let hit = try XCTUnwrap(PackageSearch(query: "命中目标").run(in: archive).hits.first)
        XCTAssertEqual(hit.line, 60001)
        let context = try hit.context(in: archive)
        XCTAssertTrue(context.clipped)
        XCTAssertGreaterThan(context.firstLine, 1)
        XCTAssertEqual((context.text as NSString).substring(with: context.selection), "命中目标")
        let preceding = (context.text as NSString).substring(to: context.selection.location)
        XCTAssertEqual(context.firstLine + preceding.filter { $0 == "\n" }.count, hit.line)
        let limited = try PackageSearch(query: "one").run(in: archive)
        XCTAssertTrue(limited.limited)
        XCTAssertEqual(limited.hits.count, PackageSearch.maxHits)
    }

    func testFullTextSearchUnityMetadata() throws {
        let archive = try Archive(fixture("Assets/Example", asset: nil, folder: true))
        let match = try XCTUnwrap(PackageSearch(query: "folderAsset", extensions: "meta").run(in: archive).hits.first)
        XCTAssertTrue(match.metadata)
        XCTAssertEqual(match.name, "Assets/Example.meta")
        XCTAssertTrue(try PackageSearch(query: "folderAsset", extensions: "cs").run(in: archive).hits.isEmpty)
    }

    @MainActor
    func testSearchResultNavigation() async throws {
        let input = String(repeating: "let x = 1\n", count: 350) + "😀 sampleTarget()\nsecondTarget()\n"
        let archive = try Archive(package("code.zip", files: ["Sources/Main.swift": Data(input.utf8)]))
        let session = Session()
        session.archive = archive
        session.nodes = Node.tree(archive.entries)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 540),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: Browser(session: session, open: {}))
        window.contentView = host
        window.layoutIfNeeded()
        func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            if let found = view as? T, !view.isHidden { return found }
            for child in view.subviews {
                if let found = find(type, in: child) { return found }
            }
            return nil
        }
        session.focusSearch.send(true)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(session.searchingContents)
        session.contentSearch = PackageSearch(query: #"\w+Target"#, extensions: "swift", regex: true)
        for _ in 0..<100 {
            window.layoutIfNeeded()
            if find(NSTableView.self, in: host)?.numberOfRows == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let list = try XCTUnwrap(find(NSTableView.self, in: host))
        XCTAssertEqual(list.numberOfRows, 2)
        for (index, expected) in ["sampleTarget", "secondTarget"].enumerated() {
            list.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            for _ in 0..<100 {
                window.layoutIfNeeded()
                if let editor = find(FoldingTextView.self, in: host),
                   (editor.string as NSString).substring(with: editor.selectedRange()) == expected { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(session.selection, "Sources/Main.swift")
            XCTAssertTrue(session.expanded.contains("Sources"))
            let text = try XCTUnwrap(find(FoldingTextView.self, in: host))
            XCTAssertEqual((text.string as NSString).substring(with: text.selectedRange()), expected)
            let ruler = try XCTUnwrap(text.enclosingScrollView?.verticalRulerView as? LineRuler)
            XCTAssertTrue(ruler.labels(in: ruler.bounds).contains { $0.0 == 351 + index })
        }
        session.focusSearch.send(false)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(session.hit)
        XCTAssertFalse(session.searchingContents)
    }
}

extension PackLensTests {
    func testSearchCancellationAndMultiline() async throws {
        let text = "first\nprefix\nline two\nline three\nlast"
        let archive = try Archive(package("multiline.zip", files: ["src.md": Data(text.utf8)]))
        let search = PackageSearch(query: #"line two\nline three|last"#, regex: true)
        let hits = try search.run(in: archive).hits
        XCTAssertEqual(hits.map(\.line), [3, 5])
        XCTAssertEqual(hits.first?.match, "line two↵line three")
        let work = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try search.run(in: archive)
        }
        do { _ = try await work.value; XCTFail("取消后不应返回结果") } catch is CancellationError {}
    }
}

extension PackLensTests {
    @MainActor
    func testMenuSearchTransferAndArchiveSwitch() async throws {
        let url = try package("log.zip", files: ["Raw/readme.md": Data("hello\nworld".utf8)])
        let menu = MenuBar(settings: AppSettings()) { _ in }
        let session = menu.session
        session.load(url)
        await session.operation?.value
        let archive = try XCTUnwrap(session.archive)
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: CompactArchiveBrowser(session: session, archive: archive) {
            EmptyView()
        }.frame(width: 820, height: 540))
        window.contentView = host
        window.layoutIfNeeded()
        menu.perform(.fullText, in: window)
        XCTAssertTrue(session.searchingContents)
        session.contentSearch = PackageSearch(query: "world", extensions: "*.md")
        session.selectHit(try XCTUnwrap(session.contentSearch.run(in: archive).hits.first))
        let copy = session.copyForWindow()
        menu.perform(.search, in: window)
        XCTAssertFalse(session.searchingContents)
        XCTAssertNil(session.hit)
        XCTAssertTrue(copy.searchingContents)
        XCTAssertEqual(copy.hit?.line, 2)
        copy.load(url)
        await copy.operation?.value
        XCTAssertNil(copy.hit)
        XCTAssertFalse(copy.searchingContents)
        XCTAssertEqual(copy.contentSearch, PackageSearch())
    }
}

extension PackLensTests {
    private func binaryLabels(_ rows: [AnalysisNode]) -> String {
        rows.map { $0.label + "\n" + binaryLabels($0.children ?? []) }.joined()
    }

    func testBinaryUniversalAndStandalone() throws {
        let source = URL(fileURLWithPath: "/bin/ls")
        XCTAssertTrue(PackageDrop.accepts(source))
        let archive = try Archive(source)
        XCTAssertEqual(archive.format, .binary)
        let item = try XCTUnwrap(archive.entries.first)
        let labels = binaryLabels(archive.analysis(for: item))
        for token in ["Mach-O", "arm64", "macOS", "libSystem.B.dylib", "UUID"] {
            XCTAssertTrue(labels.contains(token), token)
        }
        XCTAssertFalse(ResourceListing.archives.includes(item, query: ""))
        let invalid = temp.appendingPathComponent("bogus.so")
        try Data("not an ELF file".utf8).write(to: invalid)
        XCTAssertThrowsError(try Archive(invalid))
        XCTAssertThrowsError(try Archive(source, limit: 8))
    }

    func testBinaryMachLibraryInLargePackage() throws {
        var data = Data()
        func words(_ values: UInt32...) {
            for value in values {
                withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
            }
        }
        words(0xfeedfacf, 0x0100000c, 0, 6, 3, 120, 0, 0)
        words(0x32, 24, 2, 0x0d0000, 0x110201, 0)
        words(0xd, 48, 24, 0, 0x010203, 0x010000)
        data.append(contentsOf: "@rpath/Test.dylib".utf8)
        data.count = 32 + 24 + 48
        words(0x80000018, 48, 24, 0, 0x020000, 0x010000)
        data.append(contentsOf: "/usr/lib/libz.dylib".utf8)
        data.count = 9 << 20
        let path = "Payload/Demo.app/Frameworks/Test.framework/Test"
        let archive = try Archive(package("demo.ipa", files: ["A": Data([1,2,3]), path: data]))
        let item = try XCTUnwrap(archive.selection(path).first)
        let labels = binaryLabels(archive.analysis(for: item))
        for token in ["arm64", "iOS 13.0.0", "SDK 17.2.1", "@rpath/Test.dylib", "当前 1.2.3",
                      "兼容 1.0.0", "弱链接", "libz.dylib", "依赖库 (1)"] {
            XCTAssertTrue(labels.contains(token), token)
        }
        XCTAssertThrowsError(try BinaryImage(data.prefix(151)).analyze())
        XCTAssertTrue(try BinaryImage(Data([1, 2, 3])).analyze().isEmpty)
    }

    func testBinaryELFWithNoSections() throws {
        // ELF32 and ELF64, nonzero virtual base, dynamic strings and Android/GNU notes.
        for width in [4, 8] {
            var data = Data(count: 640)
            func put(_ offset: Int, _ value: Int, _ count: Int = 4) {
                for i in 0..<count { data[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
            }
            func text(_ offset: Int, _ value: String) {
                data.replaceSubrange(offset..<(offset + value.utf8.count), with: value.utf8)
            }
            let wide = width == 8
            let stride = wide ? 56 : 32
            put(0, 0x464c457f)
            put(4, wide ? 0x010102 : 0x010101)
            put(16, 3, 2)
            put(18, wide ? 183 : 40, 2)
            put(20, 1)
            put(wide ? 32 : 28, 64, width)
            put(wide ? 54 : 42, stride, 2)
            put(wide ? 56 : 44, 3, 2)
            func segment(_ index: Int, _ type: Int, _ offset: Int, _ size: Int) {
                let p = 64 + index * stride
                put(p, type)
                put(p + width, offset, width)
                put(p + 2 * width, offset + 0x4000, width)
                put(p + 4 * width, size, width)
                put(p + 5 * width, size, width)
            }
            segment(0, 1, 0, 640)
            segment(1, 2, 240, 10 * width)
            segment(2, 4, 384, 172)
            for (i, value) in [5, 0x4000 + 320, 10, 48, 1, 1, 14, 9, 0, 0].enumerated() {
                put(240 + i * width, value, width)
            }
            text(321, "libc.so\0libdemo.so\0")
            put(384, 8); put(388, 132); put(392, 1)
            text(396, "Android\0"); put(404, 24); text(408, "r26b"); text(472, "1234")
            put(536, 4); put(540, 4); put(544, 3); text(548, "GNU\0"); put(552, 0x78563412)
            let path = "lib/abi/libdemo.so"
            let archive = try Archive(package("demo.apk", files: [path: data]))
            let labels = binaryLabels(archive.analysis(for: try XCTUnwrap(archive.selection(path).first)))
            for token in [wide ? "arm64-v8a" : "ARM 32", "API · 24", "NDK · r26b", "12345678",
                          "SONAME · libdemo.so", "依赖库 (1)", "libc.so"] {
                XCTAssertTrue(labels.contains(token), token)
            }
            let file = temp.appendingPathComponent(wide ? "demo.so" : "demo.so.1")
            try data.write(to: file)
            XCTAssertTrue(PackageDrop.accepts(file))
            let single = try Archive(file)
            XCTAssertEqual(binaryLabels(single.analysis(for: try XCTUnwrap(single.entries.first))), labels)
            put(240 + width, 0x9900, width)
            XCTAssertThrowsError(try BinaryImage(data).analyze())
        }
    }

    func testBinaryRejectsMalformedOffsets() {
        XCTAssertFalse(BinaryImage(Data([0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, 61])).recognized)
        let fat = Data([0xca, 0xfe, 0xba, 0xbf, 0, 0, 0, 1]) + Data(repeating: 255, count: 32)
        XCTAssertThrowsError(try BinaryImage(fat).analyze())
        for header: [UInt8] in [[0xcf, 0xfa, 0xed, 0xfe], [0x7f, 0x45, 0x4c, 0x46], [0xca, 0xfe, 0xba, 0xbe]] {
            for length in 0...64 {
                XCTAssertThrowsError(try BinaryImage(Data(header) + Data(repeating: 255, count: length)).analyze())
            }
        }
    }
}

extension PackLensTests {
    func testBinaryLegacyFatMachO() throws {
        var image = Data()
        func append(_ fields: [UInt32], little: Bool = false) {
            for value in fields {
                withUnsafeBytes(of: little ? value.littleEndian : value.bigEndian) {
                    image.append(contentsOf: $0)
                }
            }
        }
        append([0xcafebabe, 2, 12, 9, 48, 44, 2, 7, 3, 92, 44, 2])
        append([0xfeedface, 12, 9, 2, 1, 16, 0, 0x25, 16, 0x090000, 0x0a0000], little: true)
        append([0xfeedface, 7, 3, 2, 1, 16, 0, 0x24, 16, 0x0a0a00, 0x0a0b00], little: true)
        let rows = try BinaryImage(image).analyze()
        XCTAssertEqual(rows.dropFirst().map(\.label), ["armv7", "i386"])
        XCTAssertTrue(binaryLabels(rows).contains("iOS 9.0.0"))
        XCTAssertTrue(binaryLabels(rows).contains("macOS 10.10.0"))
        image[39] = 48
        XCTAssertThrowsError(try BinaryImage(image).analyze())
    }
}

extension PackLensTests {
    @MainActor
    func testOverviewNavigationAndDistribution() async throws {
        var files = ["package/package.json": Data(#"{"name":"dev.sample","displayName":"示例","version":"2.1"}"#.utf8)]
        for i in 1...8 { files["package/file.t\(i)"] = Data(repeating: 0, count: i) }
        let session = Session()
        session.load(try package("demo.tgz", files: files))
        await session.operation?.value
        let archive = try XCTUnwrap(session.archive)
        XCTAssertNil(session.selection)
        let host = NSHostingView(rootView: ResourceDetail(session: session, a: archive).frame(width: 420, height: 480))
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        for _ in 0..<100 where session.overview == nil {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        let info = try XCTUnwrap(session.overview)
        XCTAssertEqual(info.name, "示例")
        XCTAssertEqual(info.identifier, "dev.sample")
        XCTAssertEqual(info.version, "2.1")
        XCTAssertEqual(info.distribution.last?.id, "其他")
        XCTAssertEqual(info.distribution.reduce(0) { $0 + $1.bytes }, archive.fileSize)
        XCTAssertEqual(info.distribution.reduce(0) { $0 + $1.count }, archive.fileCount)
        session.reveal(try XCTUnwrap(info.sources.first))
        XCTAssertEqual(session.selection, "package/package.json")
        session.searchingContents = true
        session.showOverview()
        XCTAssertNil(session.selection)
        XCTAssertFalse(session.searchingContents)
        session.load(try package("empty.zip", files: ["empty": Data()]))
        await session.operation?.value
        XCTAssertNil(session.overview)
        XCTAssertEqual(try PackageOverview(XCTUnwrap(session.archive)).distribution.first?.bytes, 0)
    }

    func testOverviewAndroidPlainAndMalformed() throws {
        let xml = """
        <manifest xmlns:android="http://schemas.android.com/apk/res/android" package="org.demo">
        <uses-permission android:name="test.A"/>
        <uses-permission-sdk-23 android:name="test.A"/>
        <application android:label="测试"/>
        </manifest>
        """
        let info = try PackageOverview(Archive(package("demo.aar", files: [
            "AndroidManifest.xml": Data(xml.utf8), "jni/x86_64/liba.so": Data(), "jni/arm64-v8a/liba.so": Data()
        ])))
        XCTAssertEqual(info.architectures, ["arm64-v8a", "x86_64"])
        XCTAssertEqual(info.name, "测试")
        XCTAssertEqual(info.identifier, "org.demo")
        XCTAssertEqual(info.permissions, ["test.A"])
        let broken = try PackageOverview(Archive(package("broken.apk", files: [
            "AndroidManifest.xml": Data([3, 0, 0, 0]), "META-INF/test.RSA": Data()
        ])))
        XCTAssertNil(broken.identifier)
        XCTAssertEqual(broken.distribution.count, 2)
        XCTAssertThrowsError(try Manifest(data: Data("<!DOCTYPE manifest><manifest/>".utf8)).summary())
    }

    func testOverviewAndroidResourceLabel() throws {
        var data = Data(count: 12 + 40 + 288 + 52)
        func put(_ offset: Int, _ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { data.replaceSubrange(offset..<(offset + 4), with: $0) }
        }
        put(0, 0x000c0002)
        put(4, UInt32(data.count))
        put(8, 1)
        put(12, 0x001c0001)
        put(16, 40)
        put(20, 1)
        put(28, 256)
        put(32, 32)
        data[44..<51] = Data([4, 4] + Array("Demo".utf8) + [0])
        put(52, 0x01200200)
        put(56, 340)
        put(60, 0x7f)
        put(340, 0x00200201)
        put(344, 52)
        put(348, 1)
        put(352, 1)
        put(356, 36)
        put(360, 12)
        put(376, 8)
        put(384, 0x03000008)
        XCTAssertEqual(try Manifest(data: data).resourceString(0x7f010000), "Demo")
        XCTAssertNil(try Manifest(data: data).resourceString(0x7f010001))
        put(356, .max)
        XCTAssertThrowsError(try Manifest(data: data).resourceString(0x7f010000))
    }

    func testOverviewAPKSigningBlock() throws {
        func le(_ n: Int, width: Int = 4) -> Data {
            withUnsafeBytes(of: UInt64(n).littleEndian) { Data($0.prefix(width)) }
        }
        func field(_ data: Data) -> Data { le(data.count) + data }
        let cert = try makeCertificate()
        let signed = field(Data()) + field(field(cert))
        let pair = le(0x7109871a) + field(field(field(signed)))
        let body = le(pair.count, width: 8) + pair
        let length = le(body.count + 24, width: 8)
        let block = length + body + length + Data("APK Sig Block 42".utf8)
        let end = le(0x06054b50) + Data(count: 12) + le(block.count) + Data(count: 2)
        let url = temp.appendingPathComponent("signature.apk")
        try (block + end).write(to: url)
        let first = try XCTUnwrap(APKSignature.read(url).first)
        XCTAssertEqual(first.scheme, "v2")
        XCTAssertEqual(first.certificate?.name, "demo")
        var broken = block + end
        broken[8..<16] = Data(repeating: 255, count: 8)
        try broken.write(to: url)
        XCTAssertTrue(try APKSignature.read(url).isEmpty)
    }
}

extension PackLensTests {
    // Compiled by AAPT2 and extracted from a bundletool-generated test bundle.
    private func bundleFixture(_ name: String) throws -> Data {
        try fixtureData("Bundle\(name).pb")
    }

    func testBundleOverviewAndAnalysis() throws {
        let path = "base/manifest/AndroidManifest.xml"
        let manifest = try bundleFixture("Manifest")
        let resources = try bundleFixture("Resources")
        _ = try makeCertificate()
        let signed = try signedProfile(Data("Signature-Version: 1.0\r\n".utf8), name: "TEST.RSA")
        let archive = try Archive(package("sample.aab", files: [
            path: manifest, "base/resources.pb": resources,
            "base/lib/arm64-v8a/libdemo.so": Data(), "feature/lib/x86_64/libdemo.so": Data(),
            "feature/assets/lib/other/ignored.so": Data(), "META-INF/TEST.RSA": try Data(contentsOf: signed)
        ]))
        let info = try PackageOverview(archive)
        XCTAssertNil(info.manifestNotice)
        XCTAssertEqual(info.name, "包镜示例")
        XCTAssertEqual(info.version, "1.2 (42)")
        XCTAssertEqual(info.identifier, "org.example.packlens")
        XCTAssertEqual(info.permissions, ["android.permission.CAMERA", "android.permission.INTERNET"])
        XCTAssertEqual(info.architectures, ["arm64-v8a", "x86_64"])
        XCTAssertEqual(info.sources.first, path)
        XCTAssertTrue(info.signatures.contains { $0.label == "证书" && $0.value == "demo" })
        XCTAssertTrue(info.signatures.contains { $0.label == "SHA-256" })
        let item = try XCTUnwrap(archive.entries.first { $0.path == path })
        let labels = binaryLabels(archive.analysis(for: item))
        for value in ["package · org.example.packlens", "minSdkVersion · 23", "targetSdkVersion · 35",
                      "versionCode · 42", "android.permission.CAMERA", ".Main"] {
            XCTAssertTrue(labels.contains(value), value)
        }
        let table = Manifest(data: resources)
        XCTAssertEqual(try table.bundleString("@string/app_name"), info.name)
        XCTAssertEqual(try table.bundleString("@0x7F010000"), info.name)
        XCTAssertNil(try table.bundleString("@0x7F010001"))
    }

    func testBundleModulesAndFallbacks() throws {
        let base = try bundleFixture("Manifest")
        var feature = base
        let range = try XCTUnwrap(feature.range(of: Data("CAMERA".utf8)))
        feature.replaceSubrange(range, with: "RECORD".utf8)
        let archive = try Archive(package("modules.aab", files: [
            "base/manifest/AndroidManifest.xml": base, "feature/manifest/AndroidManifest.xml": feature,
            "AndroidManifest.xml": Data(), "base/resources.pb": Data([0x12, 0xff]),
            "broken/manifest/AndroidManifest.xml": Data([0x0a, 0x02])
        ]))
        let info = try PackageOverview(archive)
        XCTAssertNotNil(info.manifestNotice)
        XCTAssertEqual(info.identifier, "org.example.packlens")
        XCTAssertEqual(info.version, "1.2 (42)")
        XCTAssertNil(info.name)
        XCTAssertTrue(info.signatures.isEmpty)
        XCTAssertEqual(info.permissions, ["android.permission.CAMERA", "android.permission.INTERNET", "android.permission.RECORD"])
        XCTAssertTrue(info.sources.contains("feature/manifest/AndroidManifest.xml"))
        let invalid = try PackageOverview(Archive(package("bad.aab", files: [
            "base/manifest/AndroidManifest.xml": Data([0x0a, 0xff]),
            "base/lib/arm64-v8a/libdemo.so": Data()
        ])))
        XCTAssertNotNil(invalid.manifestNotice)
        XCTAssertEqual(invalid.architectures, ["arm64-v8a"])
        XCTAssertNil(invalid.identifier)
    }

    func testBundleCompiledAttributesAndBounds() throws {
        func field(_ key: UInt8, _ bytes: Data) -> Data {
            Data([key << 3 | 2, UInt8(bytes.count)]) + bytes
        }
        let version = field(2, Data("versionCode".utf8)) + field(6, field(7, Data([48, 42])))
        let label = field(2, Data("label".utf8)) + field(6, field(2, field(1, Data("Demo".utf8))))
        let app = field(1, field(3, Data("application".utf8)) + field(4, label))
        let root = field(3, Data("manifest".utf8)) + field(4, version) + field(5, app)
        let result = try Manifest(data: field(1, root) + Data([0x78, 1])).summary()
        XCTAssertEqual(result.fields["versionCode"], "42")
        XCTAssertEqual(result.fields["label"], "Demo")
        let xml = Data("\n<manifest package=\"org.plain\"/>".utf8)
        XCTAssertEqual(try Manifest(data: xml).summary().fields["package"], "org.plain")
        // A 60-byte XmlElement has the same first two bytes as a newline followed by '<'.
        let short = field(3, Data("manifest".utf8)) + field(1, Data(count: 48))
        XCTAssertNoThrow(try Manifest(data: field(1, short)).summary())
        for bytes in [Data(), Data([0x0a, 0]), Data(repeating: 0xff, count: 12),
                      Data([0x0a, 0xff, 0x7f]), field(1, root).dropLast(), field(1, root) + Data([0x15])] {
            XCTAssertThrowsError(try Manifest(data: bytes).summary())
        }
    }
}

extension PackLensTests {
    private func infoComparison() throws -> PackageComparison {
        let xml = """
        <manifest xmlns:android="http://schemas.android.com/apk/res/android"
          package="org.example.packlens" android:versionName="1.1" android:versionCode="39">
          <uses-sdk android:minSdkVersion="21" android:targetSdkVersion="34"/>
          <uses-permission android:name="android.permission.INTERNET"/>
          <uses-permission android:name="android.permission.RECORD_AUDIO"/>
          <application android:label="包镜示例"/>
        </manifest>
        """
        let old = try Archive(package("PackLens-1.1.apk", files: [
            "AndroidManifest.xml": Data(xml.utf8), "lib/arm64-v8a/demo.so": Data(),
            "lib/armeabi-v7a/demo.so": Data()
        ]))
        let new = try Archive(package("PackLens-1.2.aab", files: [
            "base/manifest/AndroidManifest.xml": bundleFixture("Manifest"),
            "base/resources.pb": bundleFixture("Resources"), "base/lib/arm64-v8a/demo.so": Data(),
            "feature/lib/x86_64/demo.so": Data()
        ]))
        return try PackageComparison(old: old, new: new)
    }

    @MainActor
    func testPackageInfoDifferenceAndNavigation() throws {
        let pair = try infoComparison()
        let report = try PackageInfoDifference(pair)
        let rows = report.sections.flatMap(\.rows)
        XCTAssertEqual(report.count, 7)
        XCTAssertTrue(report.notices.isEmpty)
        XCTAssertEqual(rows.first { $0.label == "版本" }?.new, "1.2 (42)")
        XCTAssertEqual(rows.first { $0.label == "目标 SDK" }?.old, "34")
        XCTAssertEqual(rows.first { $0.label == "包名" }?.kind, .unchanged)
        XCTAssertEqual(rows.first { $0.label == "arm64-v8a" }?.kind, .unchanged)
        XCTAssertEqual(rows.first { $0.label == "armeabi-v7a" }?.kind, .removed)
        XCTAssertEqual(rows.first { $0.label == "x86_64" }?.kind, .added)
        XCTAssertEqual(rows.first { $0.label == "android.permission.CAMERA" }?.kind, .added)
        XCTAssertEqual(rows.first { $0.label == "android.permission.RECORD_AUDIO" }?.kind, .removed)
        let reverse = try PackageInfoDifference(PackageComparison(old: pair.new, new: pair.old))
        XCTAssertEqual(reverse.sections.flatMap(\.rows).first { $0.label == "android.permission.CAMERA" }?.kind, .removed)
        XCTAssertEqual(try PackageInfoDifference(PackageComparison(old: pair.old, new: pair.old)).count, 0)
        let level = ComparisonLevel(pair)
        level.query = "demo"
        level.filter = .removed
        let path = try XCTUnwrap(report.sources.first { $0.hasPrefix("base/") })
        level.reveal(path)
        XCTAssertEqual(level.selection, path)
        XCTAssertEqual(level.query, "")
        XCTAssertNil(level.filter)
    }

    func testPackageInfoIncompletePermissionsAndSigning() throws {
        let pair = try infoComparison()
        _ = try makeCertificate()
        let signed = try signedProfile(Data("Signature-Version: 1.0\r\n".utf8), name: "DEMO.RSA")
        let broken = try Archive(package("broken.aab", files: [
            "base/manifest/AndroidManifest.xml": Data([0x0a, 0xff]), "META-INF/DEMO.RSA": Data(contentsOf: signed)
        ]))
        let report = try PackageInfoDifference(PackageComparison(old: pair.new, new: broken))
        XCTAssertFalse(report.notices.isEmpty)
        XCTAssertFalse(report.sections.contains { $0.title == "权限与授权项" })
        XCTAssertFalse(report.sections.contains { $0.title == "应用信息" })
        XCTAssertTrue(report.sections.flatMap(\.changes).contains { $0.label == "SHA-256" && $0.kind == .added })
    }

    func testPackageInfoAppleUsageChange() throws {
        func app(_ version: String, _ description: String) throws -> Archive {
            let bytes = try PropertyListSerialization.data(fromPropertyList: [
                "CFBundleIdentifier": "org.example.demo", "MinimumOSVersion": version,
                "NSCameraUsageDescription": description
            ], format: .binary, options: 0)
            return try Archive(package("Demo-\(version).ipa", files: ["Payload/Demo.app/Info.plist": bytes]))
        }
        let pair = try PackageComparison(old: app("15.0", "扫码"), new: app("16.0", "扫码登录"))
        let report = try PackageInfoDifference(pair)
        XCTAssertEqual(report.count, 2)
        let row = try XCTUnwrap(report.sections.flatMap(\.changes).first { $0.label == "NSCameraUsageDescription" })
        XCTAssertEqual(row.kind, .modified)
        XCTAssertEqual(row.old, "扫码")
        XCTAssertEqual(row.new, "扫码登录")
    }
}

extension PackLensTests {
    func testAnalysisReportSinglePackage() throws {
        var files = ["base/manifest/AndroidManifest.xml": try bundleFixture("Manifest"),
                     "base/resources.pb": try bundleFixture("Resources"),
                     "base/lib/arm64-v8a/demo.so": Data("PRIVATE-BODY".utf8)]
        for index in 1...9 { files["assets/file.t\(index)"] = Data(repeating: 9, count: index) }
        let archive = try Archive(package("example.aab", files: files))
        let report = try AnalysisReport(archive: archive)
        XCTAssertNil(report.comparison)
        let item = try XCTUnwrap(report.packages.first)
        XCTAssertEqual(item.name, "包镜示例")
        XCTAssertEqual(item.distribution.count, 12)
        XCTAssertEqual(item.distribution.reduce(0) { $0 + $1.count }, archive.fileCount)
        XCTAssertEqual(item.distribution.reduce(0) { $0 + $1.bytes }, archive.fileSize)
        XCTAssertEqual(item.distribution.reduce(0) { $0 + $1.percent }, 100, accuracy: 0.0001)
        for format in ReportFormat.allCases {
            let url = temp.appendingPathComponent("报告." + format.suffix)
            try AnalysisReport.export(format, archive: archive, comparison: nil, to: url)
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(text.contains("包镜示例"))
            XCTAssertTrue(text.contains("android.permission.CAMERA"))
            XCTAssertTrue(text.contains(".t9"))
            XCTAssertFalse(text.contains(temp.path))
            XCTAssertFalse(text.contains("PRIVATE-BODY"))
        }
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: report.data(.json)) as? [String: Any])
        XCTAssertEqual(root["schemaVersion"] as? Int, 1)
        XCTAssertNil(root["comparison"])
        let json = try XCTUnwrap((root["packages"] as? [[String: Any]])?.first)
        XCTAssertEqual(json["identifier"] as? String, "org.example.packlens")
        XCTAssertEqual(json["expandedBytes"] as? Int, archive.fileSize)
        XCTAssertEqual(json["architectures"] as? [String], ["arm64-v8a"])
    }

    func testAnalysisReportComparison() throws {
        let pair = try infoComparison()
        let report = try AnalysisReport(comparison: pair)
        let changes = try XCTUnwrap(report.comparison)
        XCTAssertEqual(report.packages.map(\.role), ["old", "new"])
        XCTAssertEqual(changes.fields.count, 7)
        XCTAssertEqual(changes.files.count, pair.files.filter { $0.kind != .unchanged }.count)
        XCTAssertEqual(changes.files.reduce(0) { $0 + $1.deltaBytes }, changes.expandedDeltaBytes)
        XCTAssertEqual(changes.packageDeltaBytes, pair.new.packageSize - pair.old.packageSize)
        XCTAssertEqual(changes.distributionChanges.reduce(0) { $0 + $1.deltaBytes }, changes.expandedDeltaBytes)
        XCTAssertEqual(changes.distributionChanges.reduce(0) { $0 + $1.deltaCount }, pair.new.fileCount - pair.old.fileCount)
        XCTAssertEqual(changes.distributionChanges.first?.type, ".xml")
        XCTAssertTrue(changes.fields.contains { $0.field == "android.permission.RECORD_AUDIO" && $0.kind == .removed })
        for format in ReportFormat.allCases {
            let data = try report.data(format)
            let text = String(decoding: data, as: UTF8.self)
            XCTAssertTrue(text.contains("base/manifest/AndroidManifest.xml"))
            XCTAssertTrue(text.contains("1.2 (42)"))
            XCTAssertTrue(text.contains("1.1 (39)"))
            if format == .json {
                let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                let diff = try XCTUnwrap(root["comparison"] as? [String: Any])
                XCTAssertEqual((diff["fields"] as? [[String: Any]])?.count, 7)
                XCTAssertEqual((diff["files"] as? [[String: Any]])?.count, changes.files.count)
            }
        }
        for url in [pair.old.source, pair.new.source] {
            let original = try Data(contentsOf: url)
            XCTAssertThrowsError(try AnalysisReport.export(.json, archive: pair.new, comparison: pair, to: url))
            XCTAssertEqual(try Data(contentsOf: url), original)
        }
    }

    func testAnalysisReportEscapingAndZeroSizes() throws {
        let raw = "<script>alert(1)</script> | [click](file:///test)\n**next**"
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleDisplayName": raw, "NSCameraUsageDescription": "查看 | 图片"
        ], format: .binary, options: 0)
        let archive = try Archive(package("demo.ipa", files: ["Payload/Demo.app/Info.plist": plist]))
        let report = try AnalysisReport(archive: archive)
        let html = String(decoding: try report.data(.html), as: UTF8.self)
        XCTAssertTrue(html.contains("&lt;script&gt;"))
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertTrue(html.contains("default-src 'none'"))
        let markdown = String(decoding: try report.data(.markdown), as: UTF8.self)
        XCTAssertTrue(markdown.contains("查看 &#124; 图片"))
        XCTAssertFalse(markdown.contains("[click]("))
        XCTAssertFalse(markdown.contains("\n**next**"))
        let empty = try Archive(package("empty.zip", files: ["empty": Data()]))
        let same = try AnalysisReport(comparison: PackageComparison(old: empty, new: empty))
        XCTAssertEqual(same.packages.first?.distribution.first?.percent, 0)
        XCTAssertEqual(same.comparison?.files.count, 0)
        XCTAssertNoThrow(try same.data(.json))
        XCTAssertTrue(String(decoding: try same.data(.markdown), as: UTF8.self).contains("没有文件变更"))
    }

    func testAnalysisReportEqualSizeReplacement() throws {
        let old = try Archive(package("before.zip", files: ["a.txt": Data([1]), "stable": Data([0])]))
        let new = try Archive(package("after.zip", files: [
            "a.txt": Data([2]), "stable": Data([0]), "added.bin": Data()
        ]))
        let report = try AnalysisReport(comparison: PackageComparison(old: old, new: new))
        let diff = try XCTUnwrap(report.comparison)
        XCTAssertEqual(diff.files.count, 2)
        XCTAssertEqual(diff.counts["未变化"], 1)
        XCTAssertEqual(diff.files.first { $0.path == "a.txt" }?.kind, .modified)
        XCTAssertEqual(diff.files.first { $0.path == "a.txt" }?.deltaBytes, 0)
        XCTAssertEqual(diff.distributionChanges.first?.type, ".bin")
        XCTAssertEqual(diff.distributionChanges.first?.deltaCount, 1)
        XCTAssertEqual(diff.distributionChanges.first?.deltaBytes, 0)
    }

    func testAnalysisReportCancelledWrite() async throws {
        let pair = try infoComparison()
        let target = temp.appendingPathComponent("existing.html")
        let original = Data("original".utf8)
        try original.write(to: target)
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            try AnalysisReport.export(.html, archive: pair.new, comparison: pair, to: target)
        }
        do { try await task.value; XCTFail("应取消报告导出") } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: target), original)
    }
}

extension PackLensTests {
    private func fixtureData(_ file: String) throws -> Data {
        try Data(contentsOf: sample.deletingLastPathComponent().appendingPathComponent("Tests/Fixtures/" + file))
    }

    func testIconApplePrimaryVariantsAndFallback() throws {
        let prefix = "Payload/Demo.app/"
        let plist: [String: Any] = [
            "CFBundleDisplayName": "Demo", "NSCameraUsageDescription": "Scan",
            "CFBundleIcons": ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["Logo.png", "Missing"]]]
        ]
        var files = [
            prefix + "Info.plist": try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0),
            prefix + "Logo@3x.png": Data("invalid".utf8),
            prefix + "Logo@2x.png": try fixtureData("IconCgBI.png"),
            prefix + "Frameworks/Logo.png": try Data(contentsOf: sample.deletingLastPathComponent()
                .appendingPathComponent("docs/images/packlens.png"))
        ]
        func overview() throws -> PackageOverview {
            try PackageOverview(Archive(package(UUID().uuidString + ".ipa", files: files)), includeIcon: true)
        }
        XCTAssertEqual(try overview().icon?.width, 24)
        files[prefix + "Logo@3x~ipad.png"] = files[prefix + "Frameworks/Logo.png"]
        XCTAssertEqual(try overview().icon?.width, 256)
        files[prefix + "Logo@3x~ipad.png"] = nil
        files[prefix + "Logo@2x.png"] = nil
        let fallback = try overview()
        XCTAssertNil(fallback.icon)
        XCTAssertEqual(fallback.name, "Demo")
        XCTAssertEqual(fallback.permissions.count, 1)
    }

    func testIconMacApplication() throws {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIconFile": "Custom"],
                                                       format: .binary, options: 0)
        let archive = try Archive(package("Mac.zip", files: [
            "Demo.app/Contents/Info.plist": plist,
            "Demo.app/Contents/Resources/Custom.icns": try Data(contentsOf: sample.deletingLastPathComponent()
                .appendingPathComponent("Viewer/Resources/AppIcon.icns"))
        ]))
        XCTAssertNil(try PackageOverview(archive).icon)
        XCTAssertEqual(try PackageOverview(archive, includeIcon: true).icon?.width, 1024)
    }

    // AAPT2-linked metadata for the same manifest and @mipmap/launcher in both formats.
    private func androidIconPackage(bundle: Bool) throws -> URL {
        let prefix = bundle ? "base/" : ""
        return try package(bundle ? "Demo.aab" : "Demo.apk", files: [
            bundle ? "base/manifest/AndroidManifest.xml" : "AndroidManifest.xml":
                try bundle ? bundleFixture("IconManifest") : fixtureData("IconManifest.axml"),
            bundle ? "base/resources.pb" : "resources.arsc":
                try bundle ? bundleFixture("IconResources") : fixtureData("IconResources.arsc"),
            prefix + "res/mipmap-xhdpi-v4/launcher.png": try fixtureData("IconCgBI.png")
        ])
    }

    func testIconLinkedAndroidResources() throws {
        for bundle in [true, false] {
            let info = try PackageOverview(Archive(androidIconPackage(bundle: bundle)), includeIcon: true)
            XCTAssertEqual(info.name, "包镜示例")
            XCTAssertEqual(info.icon?.width, 24)
            XCTAssertEqual(info.permissions.count, 2)
        }
    }

    func testIconAdaptiveVectorAndWebPFallback() throws {
        let manifest = #"<manifest package="demo"><application icon="@mipmap/app"/></manifest>"#
        let adaptive = ##"<adaptive-icon><background drawable="#125599"/><foreground drawable="@drawable/logo"/></adaptive-icon>"##
        let vector = ##"<vector viewportWidth="108" viewportHeight="108"><path fillColor="#ffffff" pathData="M10 10h80v80H10Z"/></vector>"##
        var files = [
            "AndroidManifest.xml": Data(manifest.utf8),
            "res/mipmap-anydpi-v26/app.xml": Data(adaptive.utf8),
            "res/drawable/logo.xml": Data(vector.utf8),
            "res/mipmap-hdpi/app.webp": try fixtureData("Icon.webp")
        ]
        func overview() throws -> PackageOverview {
            try PackageOverview(Archive(package(UUID().uuidString + ".apk", files: files)), includeIcon: true)
        }
        let image = try XCTUnwrap(overview().icon)
        XCTAssertEqual(image.width, 512)
        let pixels = NSBitmapImageRep(cgImage: image)
        XCTAssertNotEqual(pixels.colorAt(x: 0, y: 0), pixels.colorAt(x: 256, y: 256))
        files["res/drawable/logo.xml"] = Data(#"<bitmap src="@mipmap/app"/>"#.utf8)
        XCTAssertEqual(try overview().icon?.width, 24)
        files["res/mipmap-hdpi/app.webp"] = nil
        XCTAssertNil(try overview().icon)
        XCTAssertEqual(try overview().identifier, "demo")
    }

    @MainActor
    func testIconOverviewAcrossBrowsers() async throws {
        let url = try androidIconPackage(bundle: true)
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            for mode in 0..<3 {
                let session = Session()
                session.load(url)
                await session.operation?.value
                let archive = try XCTUnwrap(session.archive)
                switch mode {
                case 0:
                    window.contentView = NSHostingView(rootView: Browser(session: session, open: {})
                        .frame(width: 980, height: 680))
                case 1:
                    window.contentView = NSHostingView(rootView: QuickPreview(session: session, settings: AppSettings(),
                        menu: nil, animated: false, anchor: .top))
                default:
                    window.contentView = NSHostingView(rootView: CompactArchiveBrowser(session: session, archive: archive) {
                        EmptyView()
                    }.frame(width: 820, height: 540))
                }
                for _ in 0..<100 where session.overview == nil {
                    window.layoutIfNeeded()
                    try await Task.sleep(for: .milliseconds(20))
                }
                window.layoutIfNeeded()
                XCTAssertEqual(session.overview?.icon?.width, 24, "mode \(mode), \(appearance)")
            }
        }
    }
}

extension PackLensTests {
    // Components.axml and Components.pb are compiled from Components.xml with
    // aapt2 link, respectively without and with --proto-format.
    func testAndroidComponentsAcrossManifestFormats() throws {
        for ext in ["xml", "axml", "pb"] {
            let path = ext == "pb" ? "base/manifest/AndroidManifest.xml" : "AndroidManifest.xml"
            let bytes = try fixtureData("Components." + ext)
            let archive = try Archive(package("components-\(ext)." + (ext == "pb" ? "aab" : "apk"), files: [path: bytes]))
            let info = try PackageOverview(archive)
            XCTAssertEqual(info.components.map(\.kind), [.activity, .activity, .alias, .service, .receiver, .provider], ext)
            XCTAssertEqual(info.components.map(\.name), [
                "org.example.demo.Home", "org.example.demo.Details", "org.example.demo.Shortcut",
                "other.lib.Sync", "org.example.demo.Notify", "org.example.demo.Data"
            ], ext)
            XCTAssertEqual(info.launchers.map(\.name), ["org.example.demo.Home", "org.example.demo.Shortcut"], ext)
            XCTAssertEqual(info.launchers.map(\.disabled), [false, true], ext)
            XCTAssertEqual(info.launchers.last?.target, "org.example.demo.Home", ext)
            let nodes = try Manifest(data: bytes).analyze()
            XCTAssertEqual(nodes.first { $0.label == "Launcher Activity (2)" }?.children?.map(\.label),
                           info.launchers.map(\.displayName), ext)
        }
    }

    func testAndroidComponentsFromFeatureModules() throws {
        let feature = """
        <manifest><application><activity name=".Search"><intent-filter>
          <action name="android.intent.action.MAIN"/><category name="android.intent.category.LAUNCHER"/>
        </intent-filter></activity></application></manifest>
        """
        let archive = try Archive(package("modules.aab", files: [
            "base/manifest/AndroidManifest.xml": try bundleFixture("Manifest"),
            "search/manifest/AndroidManifest.xml": Data(feature.utf8),
            "broken/manifest/AndroidManifest.xml": Data([0x0a, 0xff])
        ]))
        let info = try PackageOverview(archive)
        XCTAssertEqual(info.components.map(\.module), ["base", "search"])
        XCTAssertEqual(info.launchers.map(\.name), ["org.example.packlens.Search"])
        XCTAssertNotNil(info.manifestNotice)
    }

    func testAndroidComponentsExcludeUnrelatedFilters() throws {
        let xml = """
        <manifest package="org.demo">
          <queries><provider name=".External"/></queries>
          <application>
            <activity name="First"><intent-filter><action name="android.intent.action.MAIN"/></intent-filter></activity>
            <activity name="Second"><intent-filter><category name="android.intent.category.LAUNCHER"/></intent-filter></activity>
            <service name=".Sync"><intent-filter>
              <action name="android.intent.action.MAIN"/><category name="android.intent.category.LAUNCHER"/>
            </intent-filter></service>
            <activity name=".Third"><intent-filter><action name="android.intent.action.MAIN"/>
              <category name="android.intent.category.DEFAULT"/></intent-filter></activity>
          </application>
        </manifest>
        """
        let summary = try Manifest(data: Data(xml.utf8)).summary()
        XCTAssertEqual(summary.components.count, 4)
        XCTAssertFalse(summary.components.contains(where: \.isLauncher))
    }
}

extension PackLensTests {
    func testIOSDeepLinksAndTransportPolicy() throws {
        let info: [String: Any] = [
            "CFBundleIdentifier": "org.example.main",
            "CFBundleURLTypes": [["CFBundleURLSchemes": ["demo", "Demo", "pay", ""]], ["CFBundleURLSchemes": ["login"]]],
            "LSApplicationQueriesSchemes": ["external", "external"],
            "NSAppTransportSecurity": [
                "NSAllowsArbitraryLoads": false, "NSAllowsArbitraryLoadsInWebContent": true,
                "NSPinnedDomains": ["secure.example.org": ["NSPinnedCAIdentities": [["SPKI-SHA256-BASE64": "sample"]]]],
                "NSExceptionDomains": ["example.org": [
                    "NSIncludesSubdomains": true, "NSExceptionAllowsInsecureHTTPLoads": true,
                    "NSExceptionMinimumTLSVersion": "TLSv1.2", "NSExceptionRequiresForwardSecrecy": false
                ]]
            ]
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
        let path = "Payload/Main.app/Info.plist"
        let archive = try Archive(package("links.ipa", files: [path: plist]))
        let config = try XCTUnwrap(PackageOverview(archive).ios)
        XCTAssertEqual(config.schemes, ["demo", "pay", "login"])
        XCTAssertEqual(config.queries, ["external"])
        XCTAssertTrue(config.ats.contains("NSAllowsArbitraryLoads = false"))
        XCTAssertTrue(config.ats.contains("NSAllowsArbitraryLoadsInWebContent = true"))
        XCTAssertTrue(config.ats.contains { $0.contains("secure.example.org") && $0.contains("NSPinnedCAIdentities · 1 项") })
        let domain = try XCTUnwrap(config.ats.first { $0.contains("example.org") })
        for item in ["NSIncludesSubdomains = true", "NSExceptionAllowsInsecureHTTPLoads = true",
                     "NSExceptionMinimumTLSVersion = TLSv1.2", "NSExceptionRequiresForwardSecrecy = false"] {
            XCTAssertTrue(domain.contains(item), item)
        }
        let labels = binaryLabels(archive.analysis(for: try XCTUnwrap(archive.entries.first { $0.path == path })))
        XCTAssertTrue(labels.contains("login"))
        XCTAssertTrue(labels.contains(domain))
        let mac = try Archive(package("desktop.zip", files: ["Demo.app/Contents/Info.plist": plist]))
        XCTAssertNil(try PackageOverview(mac).ios)
    }

    func testIOSCapabilitiesFromSignatureAndProfile() throws {
        let groups = "com.apple.security.application-groups"
        let domains = "com.apple.developer.associated-domains"
        let values = [groups: ["group.org.demo", "group.org.demo"],
                      domains: ["applinks:*.example.org", "webcredentials:login.example.org",
                                "applinks:test.example.org?mode=developer", "activitycontinuation:example.org"]]
        let xml = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        let length = UInt32(xml.count + 28)
        var executable = Data()
        // Mach-O with LC_CODE_SIGNATURE pointing at one XML entitlements blob.
        for value: UInt32 in [0xfeedfacf, 0x0100000c, 0, 2, 1, 16, 0, 0, 0x1d, 16, 48, length] {
            withUnsafeBytes(of: value.littleEndian) { executable.append(contentsOf: $0) }
        }
        for value: UInt32 in [0xfade0cc0, length, 1, 5, 20, 0xfade7171, length - 20] {
            withUnsafeBytes(of: value.bigEndian) { executable.append(contentsOf: $0) }
        }
        executable.append(xml)
        _ = try makeCertificate()
        let allowed = ["Entitlements": [domains: ["*"], groups: ["group.org.other"]]]
        let data = try PropertyListSerialization.data(fromPropertyList: allowed, format: .xml, options: 0)
        let profile = try signedProfile(data, name: "embedded.mobileprovision")
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Demo"], format: .binary, options: 0)
        let root = "Payload/Demo.app/"
        var files = [root + "Info.plist": info, root + "Demo": executable,
                     root + "embedded.mobileprovision": try Data(contentsOf: profile)]
        let overview = try PackageOverview(Archive(package("signed.ipa", files: files)))
        let config = try XCTUnwrap(overview.ios)
        XCTAssertEqual(config.signed?.groups, ["group.org.demo"])
        XCTAssertEqual(config.signed?.domains, values[domains])
        XCTAssertEqual(config.signed?.universalLinks, ["*.example.org", "test.example.org?mode=developer"])
        XCTAssertEqual(config.profile?.groups, ["group.org.other"])
        XCTAssertEqual(config.profile?.domains, ["*"])
        XCTAssertTrue(overview.permissionNames.contains("代码签名 · " + domains))
        files[root + "Demo"] = Data(executable.dropLast())
        let fallback = try XCTUnwrap(PackageOverview(Archive(package("broken.ipa", files: files))).ios)
        XCTAssertNil(fallback.signed)
        XCTAssertEqual(fallback.profile?.domains, ["*"])
        XCTAssertEqual(fallback.sections.first { $0.title == "Universal Links" }?.items, [])
    }

    func testIOSMalformedAndAbsentSettings() {
        let config = IOSConfiguration(info: [
            "CFBundleURLTypes": ["bad", ["CFBundleURLSchemes": [42, "demo", " "]]],
            "NSAppTransportSecurity": ["NSExceptionDomains": ["broken.test": false]]
        ])
        XCTAssertEqual(config.schemes, ["demo"])
        XCTAssertEqual(config.ats, ["例外域名 · broken.test · 格式无效"])
        XCTAssertTrue(IOSConfiguration(info: [:]).ats.isEmpty)
    }
}

extension PackLensTests {
    func testSDKAndroidMultiDexAndFeatureModules() throws {
        // D8 fixture built from empty stub classes, including React and a
        // misleading com.google.firebaseother namespace as negative controls.
        let dex = try fixtureData("SDKClasses.dex")
        let manifest = Data("""
        <manifest package="org.demo"><application>
          <provider name="com.google.firebase.provider.FirebaseInitProvider"/>
          <activity name="com.facebook.FacebookActivity"/>
          <service name="com.adjust.sdk.AdjustService"/>
          <receiver name="com.appsflyer.SingleInstallBroadcastReceiver"/>
        </application></manifest>
        """.utf8)
        for bundle in [true, false] {
            let path = bundle ? "feature/dex/classes2.dex" : "classes2.dex"
            let xml = bundle ? "feature/manifest/AndroidManifest.xml" : "AndroidManifest.xml"
            let properties = bundle ? "base/root/firebase-common.properties" : "firebase-common.properties"
            var files = [path: dex, xml: manifest,
                         properties: Data("version=21.0.0\nclient=firebase-common\n".utf8)]
            if bundle { files["base/manifest/AndroidManifest.xml"] = try bundleFixture("Manifest") }
            let archive = try Archive(package(bundle ? "sdk.aab" : "sdk.apk", files: files))
            let report = try XCTUnwrap(PackageOverview(archive, includeSDKs: true).sdks)
            XCTAssertFalse(report.incomplete)
            XCTAssertEqual(report.matches.map(\.name), ["Adjust", "AppsFlyer", "Facebook", "Firebase", "Sentry"])
            for match in report.matches {
                XCTAssertTrue(match.evidence.contains { $0.code && $0.path == path })
                if match.name != "Sentry" { XCTAssertTrue(match.evidence.contains { $0.path == xml }) }
            }
            let evidence = report.matches.flatMap(\.evidence)
            XCTAssertTrue(evidence.contains { $0.path == properties && $0.detail.contains("21.0.0") })
            XCTAssertFalse(evidence.contains { $0.detail.contains("React") || $0.detail.contains("firebaseother") })
        }
    }

    func testSDKRejectsStringsAndMalformedDex() throws {
        var dex = try fixtureData("SDKClasses.dex")
        var budget = 0
        XCTAssertThrowsError(try BinaryImage(dex).visitDexClasses(budget: &budget) { _ in })
        for offset in [32, 36, 40, 60, 68, 100] {
            var damaged = dex
            damaged.replaceSubrange(offset..<(offset + 4), with: Data(repeating: 255, count: 4))
            budget = 100
            XCTAssertThrowsError(try BinaryImage(damaged).visitDexClasses(budget: &budget) { _ in })
        }
        dex.replaceSubrange(96..<104, with: Data(count: 8))
        let xml = Data("""
        <manifest package="org.demo"><application>
          <activity name="com.facebook.react.ReactActivity"/>
          <service name="com.adjust.sdkfake.App"/>
          <activity-alias name="com.appsflyer.Fake" targetActivity=".Main"/>
        </application></manifest>
        """.utf8)
        var files = ["AndroidManifest.xml": xml, "classes.dex": dex,
                     "assets/classes.dex": try fixtureData("SDKClasses.dex"),
                     "assets/Firebase.txt": Data("FBSDKSettings".utf8)]
        let clean = try Archive(package("clean.apk", files: files))
        let report = try XCTUnwrap(PackageOverview(clean, includeSDKs: true).sdks)
        XCTAssertTrue(report.matches.isEmpty)
        XCTAssertFalse(report.incomplete)
        files["classes.dex"] = Data(dex.prefix(80))
        let damaged = try Archive(package("damaged.apk", files: files))
        let info = try PackageOverview(damaged, includeSDKs: true)
        XCTAssertEqual(info.identifier, "org.demo")
        XCTAssertEqual(info.sdks?.incomplete, true)
    }

    func testSDKAppleStaticClassesFrameworksAndResources() throws {
        // One 64-bit LC_SEGMENT_64 with a single __objc_classname section.
        let names = Data("FIRApp\0FBSDKSettings\0AppsFlyerLib\0ADJConfig\0".utf8)
        var binary = Data(count: 184)
        for (offset, value): (Int, UInt32) in [(0, 0xfeedfacf), (4, 0x0100000c), (12, 2), (16, 1),
                                               (20, 152), (32, 0x19), (36, 152), (96, 1),
                                               (144, UInt32(names.count)), (152, 184)] {
            withUnsafeBytes(of: value.littleEndian) { binary.replaceSubrange(offset..<(offset + 4), with: $0) }
        }
        binary.replaceSubrange(104..<120, with: "__objc_classname".utf8)
        binary.append(names)
        let app = "Payload/Demo.app/"
        let framework = app + "Frameworks/AdjustSdk.framework/"
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleExecutable": "Demo", "FacebookAppID": "private-id", "GADApplicationIdentifier": "secret"
        ], format: .binary, options: 0)
        let version = try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": "5.1.0"],
                                                          format: .binary, options: 0)
        let archive = try Archive(package("sdk.ipa", files: [
            app + "Info.plist": plist, app + "Demo": binary,
            framework + "AdjustSdk": Data(binary.prefix(16)) + Data(count: 16),
            framework + "Info.plist": version, app + "FirebaseCore_Privacy.bundle/PrivacyInfo.xcprivacy": Data(),
            app + "notes.txt": Data("SentryClient".utf8), "other/UnityAds.framework/UnityAds": binary
        ]))
        let report = try XCTUnwrap(PackageOverview(archive, includeSDKs: true).sdks)
        XCTAssertFalse(report.incomplete)
        XCTAssertEqual(report.matches.filter(\.hasCode).map(\.name), ["Adjust", "AppsFlyer", "Facebook", "Firebase"])
        XCTAssertEqual(report.matches.filter { !$0.hasCode }.map(\.name), ["Google Mobile Ads"])
        let evidence = report.matches.flatMap(\.evidence)
        XCTAssertTrue(evidence.contains { $0.detail == "AdjustSdk.framework · 5.1.0" })
        XCTAssertTrue(evidence.contains { $0.detail == "FirebaseCore_Privacy.bundle" })
        XCTAssertFalse(evidence.contains { $0.detail.contains("private-id") || $0.detail.contains("secret") })
        XCTAssertTrue(evidence.allSatisfy { archive.entries.map(\.path).contains($0.path) })
    }
}

extension PackLensTests {
    func testPermissionCategoriesPreserveDeclarations() throws {
        let names = ["android.permission.CAMERA", "android.permission.ACCESS_FINE_LOCATION",
                     "android.permission.READ_MEDIA_IMAGES", "android.permission.INTERNET",
                     "android.permission.RECORD_AUDIO", "android.permission.BLUETOOTH_CONNECT",
                     "android.permission.READ_CONTACTS", "android.permission.READ_CALENDAR",
                     "android.permission.CALL_PHONE", "android.permission.POST_NOTIFICATIONS",
                     "android.permission.BODY_SENSORS", "com.google.android.gms.permission.AD_ID",
                     "android.permission.WAKE_LOCK", "org.demo.permission.CAMERA"]
        let declarations = names.map { "<uses-permission name=\"\($0)\"/>" }.joined()
        let archive = try Archive(package("groups.apk", files: [
            "AndroidManifest.xml": Data("<manifest package=\"org.demo\">\(declarations)<application/></manifest>".utf8)
        ]))
        let info = try PackageOverview(archive)
        XCTAssertEqual(info.permissionGroups.map(\.category), PermissionCategory.allCases)
        XCTAssertEqual(info.permissions, names)
        let groups = PermissionGroup.groups(permissions: [
            "代码签名 · com.apple.security.application-groups", "描述文件 · aps-environment"
        ], descriptions: ["NSCameraUsageDescription": "定位网络", "NSLocationAlwaysAndWhenInUseUsageDescription": "位置",
                          "NSLocalNetworkUsageDescription": "发现设备", "NSUnrecognizedUsageDescription": "相机"])
        XCTAssertEqual(groups.map(\.category), [.camera, .location, .storage, .network, .notifications, .other])
        XCTAssertEqual(groups[0].items, ["NSCameraUsageDescription · 定位网络"])
        XCTAssertEqual(groups[2].items, ["代码签名 · com.apple.security.application-groups"])
        XCTAssertEqual(groups.last?.items, ["NSUnrecognizedUsageDescription · 相机"])
        let json = try AnalysisReport(archive: archive).data(.json)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        let item = try XCTUnwrap((object["packages"] as? [[String: Any]])?.first)
        XCTAssertEqual((item["permissionGroups"] as? [[String: Any]])?.count, names.count)
        XCTAssertEqual(item["permissions"] as? [String], names.sorted())
    }

    private func sdkArchive(_ name: String, component: String, versions: [String: String], broken: Bool = false) throws -> Archive {
        let bundle = name.hasSuffix(".aab")
        let manifest = """
        <manifest package="org.demo"><uses-permission name="android.permission.CAMERA"/>
        <application><service name="\(component)"/></application></manifest>
        """
        var files = [bundle ? "base/manifest/AndroidManifest.xml" : "AndroidManifest.xml": Data(manifest.utf8)]
        for (module, version) in versions {
            let client = String(module.split(separator: "/").last ?? "")
            files[module + ".properties"] = Data("client=\(client)\nversion=\(version)\n".utf8)
        }
        if broken { files[bundle ? "base/dex/classes.dex" : "classes.dex"] = Data([1, 2]) }
        return try Archive(package(name, files: files))
    }

    func testSDKDifferencesAcrossAPKAndBundleAndExport() throws {
        let old = try sdkArchive("old.apk", component: "com.adjust.sdk.Sync",
                                 versions: ["firebase-common": "20.1.0", "firebase-auth": "3.2.0"])
        let new = try sdkArchive("new.aab", component: "com.appsflyer.Tracker",
                                 versions: ["base/root/firebase-common": "21.0.0", "feature/root/firebase-auth": "3.3.1"])
        let pair = try PackageComparison(old: old, new: new)
        let info = try PackageInfoDifference(pair)
        let changes = info.sections.flatMap(\.changes)
        XCTAssertEqual(changes.count, 3)
        let rows = info.sections.flatMap(\.rows)
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        XCTAssertEqual(rows.filter { $0.kind != .unchanged }.map(\.id), changes.map(\.id))
        XCTAssertEqual(changes.first { $0.label == "Adjust" }?.kind, .removed)
        XCTAssertEqual(changes.first { $0.label == "AppsFlyer" }?.kind, .added)
        let version = try XCTUnwrap(changes.first { $0.label == "Firebase" })
        XCTAssertEqual(version.kind, .modified)
        XCTAssertTrue(version.old?.contains("firebase-common · 20.1.0") == true)
        XCTAssertTrue(version.new?.contains("firebase-auth · 3.3.1") == true)
        let reverse = try PackageInfoDifference(PackageComparison(old: new, new: old))
        XCTAssertEqual(reverse.sections.flatMap(\.changes).first { $0.label == "Adjust" }?.kind, .added)
        XCTAssertEqual(try PackageInfoDifference(PackageComparison(old: old, new: old)).count, 0)
        let report = try AnalysisReport(comparison: pair)
        for format in ReportFormat.allCases {
            let text = String(decoding: try report.data(format), as: UTF8.self)
            for token in ["第三方 SDK · 新增", "第三方 SDK · 移除", "第三方 SDK · 版本变化", "20.1.0", "21.0.0", "相机"] {
                XCTAssertTrue(text.contains(token), "\(format) · \(token)")
            }
        }
    }

    func testSDKUnknownOrConflictingVersionsAndFailedScans() throws {
        let old = try sdkArchive("old.apk", component: "com.adjust.sdk.Sync",
                                 versions: ["firebase-common": "20", "firebase-auth": "4"])
        let new = try sdkArchive("new.aab", component: "com.adjust.sdk.Sync", versions: [
            "base/root/firebase-common": "21", "feature/root/firebase-common": "22",
            "base/root/firebase-auth": "unknown", "base/root/firebase-installations": "5"
        ])
        let report = try PackageInfoDifference(PackageComparison(old: old, new: new))
        XCTAssertEqual(report.count, 0)
        XCTAssertEqual(report.sections.flatMap(\.rows).first { $0.label == "Firebase" }?.kind, .unchanged)
        let damaged = try sdkArchive("broken.apk", component: "org.demo.Sync", versions: [:], broken: true)
        for pair in [try PackageComparison(old: old, new: damaged), try PackageComparison(old: damaged, new: old)] {
            let info = try PackageInfoDifference(pair)
            XCTAssertTrue(info.notices.contains { $0.contains("SDK 扫描不完整") })
            XCTAssertTrue(info.sections.contains { $0.title == "权限 · 相机" })
            XCTAssertEqual(info.count, 0)
        }
    }

    func testSDKFrameworkVersionsAndApplePermissionDiff() throws {
        func app(_ name: String, _ version: String, _ description: String) throws -> Archive {
            let root = "Payload/Demo.app/"
            let path = root + "Frameworks/AppsFlyerLib.framework/"
            let plist = try PropertyListSerialization.data(fromPropertyList: ["NSPhotoLibraryUsageDescription": description],
                                                           format: .binary, options: 0)
            let metadata = try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": version],
                                                              format: .binary, options: 0)
            return try Archive(package(name, files: [root + "Info.plist": plist, path + "Info.plist": metadata]))
        }
        let pair = try PackageComparison(old: app("old.ipa", "6.2.0", "图片"), new: app("new.ipa", "6.3.0", "选择图片"))
        let report = try PackageInfoDifference(pair)
        XCTAssertEqual(report.count, 2)
        let sdk = try XCTUnwrap(report.sections.first { $0.title == "第三方 SDK · 版本变化" }?.changes.first)
        XCTAssertEqual(sdk.label, "AppsFlyer")
        XCTAssertTrue(sdk.new?.contains("6.3.0") == true)
        XCTAssertEqual(report.sections.first { $0.title == "权限 · 存储与媒体" }?.changes.first?.old, "图片")
    }
}

extension PackLensTests {
    func testSDKMavenVersionsMatchCoordinates() throws {
        func build(_ name: String, _ version: String) throws -> Archive {
            let manifest = Data("<manifest package=\"org.demo\"><application/></manifest>".utf8)
            let metadata = Data("groupId=com.appsflyer\nartifactId=af-android-sdk\nversion=\(version)\n".utf8)
            return try Archive(package(name, files: [
                "AndroidManifest.xml": manifest,
                "META-INF/maven/com.appsflyer/af-android-sdk/pom.properties": metadata,
                "META-INF/maven/com.adjust.sdk/adjust-android/pom.properties": metadata
            ]))
        }
        let pair = try PackageComparison(old: build("a.apk", "6.15.0"), new: build("b.apk", "6.17.0"))
        let changes = try PackageInfoDifference(pair).sections.flatMap(\.changes)
        XCTAssertEqual(changes.map(\.label), ["AppsFlyer"])
        XCTAssertTrue(changes.first?.new?.contains("af-android-sdk · 6.17.0") == true)
    }
}
