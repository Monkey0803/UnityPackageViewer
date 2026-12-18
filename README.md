<p align="center">
  <img src="docs/images/packlens.png" width="96" height="96" alt="PackLens 应用图标">
</p>

<h1 align="center">PackLens · 包镜</h1>

<p align="center">在 Mac 上浏览开发包、定位体积增长、对比两个版本的权限和文件变化。</p>

<p align="center">
  <a href="https://github.com/Monkey0803/UnityPackageViewer/releases/download/v1.1/PackLens-1.1-9-arm64-adhoc.dmg"><strong>下载 PackLens 1.1（Build 9）DMG</strong></a> ·
  <a href="https://github.com/Monkey0803/UnityPackageViewer/releases/latest">最新发布</a> ·
  <a href="docs/GUIDE.md">使用指南</a> ·
  <a href="docs/GUIDE.md#快捷键">快捷键</a>
</p>

<p align="center">macOS 14 及以上 · Apple Silicon（arm64）· 无需安装 Unity 或 Android SDK</p>

| [体积分析](docs/GUIDE.md#包体积分析) | [包信息对比](docs/GUIDE.md#双包差异对比) |
| :---: | :---: |
| [![按目录查看展开体积和占比的矩形树图](docs/images/size-analysis.png)](docs/images/size-analysis.png) | [![对比 APK 与 AAB 的版本、SDK、架构和权限](docs/images/package-comparison.png)](docs/images/package-comparison.png) |

## 下载安装

1. 下载 [Apple Silicon 版 DMG](https://github.com/Monkey0803/UnityPackageViewer/releases/download/v1.1/PackLens-1.1-9-arm64-adhoc.dmg)，打开镜像，将 `PackLens.app` 拖入「应用程序」。也可在 [发布页](https://github.com/Monkey0803/UnityPackageViewer/releases/tag/v1.1) 下载 PKG 安装包或 ZIP 压缩包。
2. 启动 PackLens，拖入一个包查看总览，或同时拖入两个包对比版本。也可以按 **⌘O** 选择文件。
3. 想快速查看时，在 Finder 中选中文件，按 **空格键**。如果只显示图标，请检查 [Quick Look 扩展设置](docs/GUIDE.md#finder-快速查看)。

> [!IMPORTANT]
> v1.1 使用 ad hoc 本地签名，未经 Developer ID 签名和 Apple 公证。首次启动时 macOS 可能会阻止打开。请先确认下载来源和校验值，再参阅 [Apple 安全打开指南](https://support.apple.com/zh-cn/102445)。

<details>
<summary>校验 v1.1 下载文件的 SHA-256</summary>

将 [校验文件](https://github.com/Monkey0803/UnityPackageViewer/releases/download/v1.1/PackLens-1.1-9-arm64-adhoc.dmg.sha256) 与 DMG 保存在同一目录。在该目录打开终端，运行以下命令。结果应显示 `OK`。

```sh
shasum -a 256 -c PackLens-1.1-9-arm64-adhoc.dmg.sha256
```

</details>

## 常用操作

| 你想做什么 | 操作方法 |
| --- | --- |
| 查看应用信息 | 打开包后查看名称、版本、包名、架构、签名和权限。1.1 开发版可放大、复制应用图标并导出 PNG。[查看字段来源](docs/GUIDE.md#包信息总览) |
| 找到包里的代码或配置 | 按 **⌥⌘F** 搜索当前层文本，可用正则表达式和扩展名过滤。点击结果跳到对应行。[搜索示例](docs/GUIDE.md#包内全文搜索) |
| 排查包体积增长 | 点击「体积分析」查看大文件和重复资源。对比两个包时，切换到「体积变化」按增减字节数定位文件。[统计口径](docs/GUIDE.md#包体积分析) |
| 核对新版权限和依赖 | 打开旧版后按 **⇧⌘D** 选择新版，在「包信息对比」中勾选「仅看变化」。选中具体的 Mach-O 或 SO 可查看动态依赖。[二进制库分析](docs/GUIDE.md#二进制库分析) |
| 导出资源 | 把单个文件拖到 Finder，或按 **⌥⌘E** 导出所选目录。Unity 资源可同时导出 `.meta`。[导出规则](docs/GUIDE.md#导出与限制) |
| 分享分析结果 | 点击「导出分析报告」，可导出 HTML 供离线查看、Markdown 用于评审或 JSON 供脚本处理。[报告字段](docs/GUIDE.md#分析报告导出) |

> **对比 Android 版本时，尽量选择相同格式的包。** APK 和 AAB 的目录结构不同。按路径对比时，同一资源换了位置会显示为删除和新增。跨格式核对权限或 ABI 时，可直接使用「包信息对比」。

## 支持的文件

| 类型 | 格式 | 可以查看的内容 |
| --- | --- | --- |
| Unity | `.unitypackage` | 原始资源路径、GUID 引用、Prefab 层级、缩略图和 `.meta` |
| Android 与 Java | `.apk`、`.aab`、`.aar`、`.jar` | AXML、protobuf 和文本清单，模块权限、原生库及嵌套归档 |
| iOS | `.ipa` | `Info.plist`、主程序、Framework、用途说明与描述文件 |
| macOS | `.dmg`、`.pkg` | 磁盘分区、应用目录、安装包组件、Payload 和脚本 |
| 原生二进制 | Mach-O、`.dylib`、`.macho`、`.so`、无扩展名程序 | 架构、版本、构建标识、动态依赖与搜索路径 |
| UPM、npm 与通用归档 | `.tgz`、`.tar.gz`、`.tar`、`.zip` | `package.json`、目录树、文本、图片与嵌套包 |
| 描述文件与证书 | `.mobileprovision`、`.provisionprofile`、`.p7b`、`.cer`、`.crt`、`.pem` | Apple 和 HarmonyOS 描述文件、证书主体、有效期及指纹 |

## 数据与使用限制

- PackLens 在本机只读解析，不安装应用、不执行包内代码、不反编译。主窗口和菜单栏会只读挂载未加密的 DMG，Finder 快速查看仅读取镜像元数据。
- 签名信息仅供查看，未验证签名或信任链。权限列表反映包内声明。分享报告前，请检查文件名、证书信息和用途说明。
- 主应用当前浏览路径累计展开上限为 **16 GiB**，Finder 快速查看为 **1 GiB**。大包需要额外的临时磁盘空间。[查看预览、嵌套和导出限制](docs/GUIDE.md#导出与限制)

## 从源码构建

使用 Xcode 26 或更新版本打开 `PackLens.xcodeproj`，选择 `PackLens` 方案。按 **⌘R** 运行，按 **⌘U** 测试。项目使用 Swift 6，目标架构为 arm64。

在项目根目录运行以下命令，可生成测试样包、执行测试并打包本地签名版。

```sh
scripts/ci-fixture.sh
xcodebuild -scheme PackLens -derivedDataPath .build -destination 'platform=macOS,arch=arm64' test
scripts/release.sh
open .build/Build/Products/Release/PackLens.app
```

样包脚本会保留已有的 `mn_test1210.unitypackage`。镜像测试需要允许系统挂载和推出临时卷。打包脚本校验主应用与 Quick Look 扩展的版本和签名，在 `.build/dist/` 生成三种格式和各自的 SHA-256 校验文件。GitHub Actions 也会将它们放入 `PackLens-arm64-adhoc` 构建产物中。

| 格式 | 安装方式 |
| --- | --- |
| DMG | 打开磁盘镜像，将 PackLens 拖到「应用程序」快捷方式，然后推出镜像 |
| PKG | 打开安装器，按提示将 PackLens 安装到 `/Applications`，需要管理员授权 |
| ZIP | 解压后将 PackLens 拖入「应用程序」 |

三种格式均包含同一份本地签名的应用。DMG 和 PKG 未使用 Developer ID 签名，所有产物均未公证，macOS 可能会阻止打开或安装。

[构建记录](https://github.com/Monkey0803/UnityPackageViewer/actions/workflows/macos.yml) · [验收与发布说明](docs/RELEASE.md) · [反馈问题](https://github.com/Monkey0803/UnityPackageViewer/issues)
