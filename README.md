# UnityPackage Viewer

仅适用于 Apple Silicon 的 macOS 14+ 本地查看器。无需安装 Unity 或第三方运行环境。应用只读打开包，不运行资源中的代码。

## 使用

双击同目录的 `UnityPackage Viewer.app`，将一个 `.unitypackage` 拖进窗口。也可以按 ⌘O，或从 Finder 的「打开方式」选择本应用。应用以备选查看器注册，不主动修改默认打开方式。

- 在左侧导航或搜索路径，右键可复制路径或导出。⌘N 新建窗口，文件菜单可访问最近打开的包。
- JSON 可在格式化与原文间切换，Plist 可浏览属性树或 XML。文本支持 ⌘F、选择、复制和基础语法高亮。PNG 等图片可缩放，点击百分比恢复预览原始尺寸。
- 选中资源可切换到包内附带的 .meta 或缩略图。Unity 序列化文本按文本展示，不渲染模型或场景。
- 工具栏导出全部（⇧⌘E），底栏导出所选文件或目录。两者都保留完整相对路径，例如选择一个文件时也会在目标目录下建立 Assets 子目录。
- 默认只导出资源，需要保留 Unity GUID 时勾选「同时导出 .meta」。重名默认保留两者，也可跳过或替换。替换会覆盖目标普通文件。取消或失败时已完成的文件会保留。
- 「显示」菜单可选择跟随系统、浅色或深色。

## 构建及测试

使用 Xcode 26 或更新版本打开 `UnityPackageViewer.xcodeproj`，选择 UnityPackageViewer 方案。⌘R 运行，⌘U 测试。命令行构建和运行测试使用以下命令。

```sh
xcodebuild -scheme UnityPackageViewer -derivedDataPath .build -destination 'platform=macOS,arch=arm64' test
xcodebuild -scheme UnityPackageViewer -derivedDataPath .build -destination 'platform=macOS,arch=arm64' -configuration Release build
open '.build/Build/Products/Release/UnityPackage Viewer.app'
```

Finder 关联使用 Release 版。Debug 使用独立的应用标识，并声明不参与文档打开方式。分发时将 Release 产物移至目标目录，避免同一台 Mac 上出现多个同标识的应用副本。

应用及测试均使用 Swift 6 和 arm64。Release 采用本地签名，未做 Developer ID 分发签名或公证。样例集成测试读取工程根目录的 mn_test1210.unitypackage，缺少时跳过对应测试。包内配置不随应用分发。

## 格式及限制

支持常规 gzip 压缩的 TAR/USTAR Unity 包。以 GUID 聚合 pathname、asset、asset.meta 和 preview.png。支持文件夹的 folderAsset 标记。拒绝链接、特殊 TAR 记录（包括 PAX 扩展）、路径穿越、冲突路径和不完整资源。

后台解压至私有临时文件并映射读取，映射后移除临时目录项。请为展开的数据预留磁盘空间，单包解压上限 16 GiB。UTF-8 文本最多预览前 1 MiB，高亮前 128 Ki 个 UTF-16 单元。图片输入上限 64 MiB，预览长边最多 4096 像素。二进制文件显示前 4 KiB 的十六进制。预览限制不影响原始字节导出。

### 拖放回归测试

`WindowDropTests` 在独立的测试窗口中加载实际的 Browser 视图。测试从另一个窗口取得样例 URL，用独立拖放板和模拟的 NSDraggingInfo 调用已注册的 AppKit 接收视图，覆盖欢迎页、正文预览、目录栏和取消拖放。测试验证资源数、原始路径、目录树及默认选中项，不操作系统鼠标。它不覆盖 Finder 到应用之间的系统事件分发。

```sh
xcodebuild -scheme UnityPackageViewer -derivedDataPath .build -destination 'platform=macOS,arch=arm64' test -only-testing:ViewerTests/WindowDropTests
```
