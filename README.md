# PackLens（包镜）

适用于 Apple Silicon、macOS 14+ 的本地开发包查看器。只读浏览、分析和导出资源，无需安装 Unity、Android SDK 或第三方运行环境。应用不运行包内代码，不安装应用，不反编译。

## 打开与浏览

启动 `PackLens.app`，拖入一个本地文件，或按 ⌘O。也可在 Finder 的「打开方式」中选择 PackLens。⌘N 新建窗口。文件菜单可访问最近打开的外层归档，「显示」菜单可切换浅色、深色或跟随系统。

| 类型 | 扩展名 | 支持内容 |
| --- | --- | --- |
| Unity 资源包 | `.unitypackage` | 按 GUID 还原路径，可切换资源、附带的 .meta 与缩略图 |
| UPM、npm、通用归档 | `.tgz`、`.tar.gz`、`.tar`、`.zip` | 保留原始目录与普通 .meta 文件，优先显示 package/package.json |
| Android 和 Java | `.aar`、`.jar`、`.apk`、`.aab` | 查看资源、依赖、类库和清单。AAR 需为 ZIP 格式 |
| iOS | `.ipa` | 查看 Payload、Info.plist、Framework 和动态库 |

左侧可按路径搜索，右键可复制路径或导出。双击包内归档或点击行尾箭头进入下一层，例如 AAR 中的 classes.jar。点击顶部面包屑返回，恢复选中项、搜索内容及展开状态。

## 菜单栏快速预览

- 单击菜单栏的包裹图标，可打开文件或选择最近的归档。也可从 Finder 把一个支持的本地文件直接拖到图标上。图标高亮后松手，浮窗会展开。系统开启「减少动态效果」时会简化动画。
- 浮窗支持搜索路径、预览内容、进入嵌套包和返回上层。较慢的读取可取消。点击外部或按 Esc 收起，重新打开时保留浏览状态。点击「关闭文件」释放浮窗中的归档。
- 选择「在主窗口打开」可带着当前层级、搜索、展开和选中状态继续浏览或导出。主窗口和浮窗之后独立操作。
- 「显示」菜单和浮窗齿轮均可切换菜单栏图标（默认显示）及「登录时自动启动」（默认关闭）。建议先将 Release 应用放在固定位置。若系统要求批准，请在系统设置的登录项中确认。
- 登录启动时保留 Dock 图标并收起主窗口。手动启动或点击 Dock 可打开主窗口。关闭所有窗口后仍可使用菜单栏，按 ⌘Q 完全退出。

## 内容与分析

- 选择支持分析的文件后，通过「分析 / 内容」切换。无法解析或超限时仍可查看原文或十六进制。
- **Unity** 支持常见文本序列化的 .prefab、.unity、.asset 和 .mat。按 GameObject、Transform 与 RectTransform 引用组织层级，展示组件及属性行。可点击包内可解析的 GUID 引用跳转。不展开外部 Prefab，不渲染场景或模型。
- **Android** 解析二进制 AXML 格式 AndroidManifest.xml 中的包名、版本、SDK、权限和组件。资源 ID 保留引用值。普通 XML 使用源码预览，AAB 的 protobuf 清单不做结构化解析。
- **iOS** 选择 Info.plist 查看应用名称、标识、版本、最低系统要求和同目录下的库。支持独立的 .entitlements 属性文件，不提取签名中的权限。
- **文本** 支持 ⌘F、行号、复制，以及 Swift、Objective-C、C/C++、C#、Shader、Java、Kotlin、Gradle、Lua、Python、JS/TS、Shell、XML 和配置文件的基础高亮。JSON、JSONL、NDJSON、asmdef、asmref 可切换格式化与原文，Plist 和 Entitlements 可切换属性树与 XML。
- **JSONL / NDJSON** 按行格式化，记录间留空行，保留字段顺序、数字精度和转义。无法解析的行原样显示。预览被截断时仅格式化完整行，切换到原文可查看末尾片段。格式化结果超过 4 MiB 时回退到原文。
- **文档** 支持 CSV/TSV 表格及 Markdown 基础渲染（标题、列表、行内样式和代码），可切回原文。不会加载远程图片。
- **图片** 沿用 PNG、JPEG、WebP、GIF、TIFF、HEIC、BMP、ICO 静态预览及缩放。音视频和 PDF 仅按普通文件浏览和导出。

## 导出与限制

工具栏导出当前归档的全部文件（⇧⌘E），底栏导出所选文件或目录，保留相对路径。UnityPackage 默认只导出资源，需要 GUID 时勾选「同时导出 .meta」。重名默认保留两者，也可跳过或替换普通文件。取消或失败时已写入的文件会保留。

- 使用系统 libarchive 读取 ZIP 系列和 TAR 系列。ZIP 系列跳过链接和特殊文件，底栏显示跳过数量，导出时不会创建或跟随链接。TAR 系列仍拒绝链接和特殊文件。UnityPackage 使用 gzip 和常规 TAR/USTAR 解析，不支持特殊 TAR 记录。拒绝加密归档、路径穿越及冲突路径。
- 每包最多 100,000 条记录，允许进入 5 层嵌套，当前路径累计展开上限 16 GiB。后台使用私有临时文件和映射读取，进入嵌套归档需要额外的临时磁盘空间。
- UTF-8 文本预览前 1 MiB，高亮前 128 Ki 个 UTF-16 单元。表格限 5,000 行、100 列和 50,000 个单元格。Markdown 渲染限 256 KiB、5,000 行。开发包分析限单文件 8 MiB，Unity 解析最多 100,000 行。
- 图片输入上限 64 MiB，预览长边最多 4096 像素。二进制预览前 4 KiB。预览限制不影响原始字节导出。

## 构建与测试

使用 Xcode 26 或更新版本打开 `PackLens.xcodeproj`，选择 PackLens 方案，⌘R 运行，⌘U 测试。Swift 6、arm64。

```sh
xcodebuild -scheme PackLens -derivedDataPath .build -destination 'platform=macOS,arch=arm64' test
xcodebuild -scheme PackLens -derivedDataPath .build -destination 'platform=macOS,arch=arm64' -configuration Release build
open .build/Build/Products/Release/PackLens.app
```

测试使用系统 tar 和 zip 生成本地样本。Tests/Fixtures/Manifest.axml 是通过 aapt2 编译同目录 AndroidManifest.xml 得到的二进制样本。工程根目录若缺少 mn_test1210.unitypackage，对应的样例集成测试会跳过。样例不随应用分发。

Release 采用本地签名，未经 Developer ID 签名或公证。沿用 UnityPackage Viewer 的 Bundle ID 和外观设置。Release 注册为备选查看器，Debug 使用独立标识且不参与文件关联。为避免 Finder 打开旧版，日常使用时请只保留一个活动的 Release 副本。
