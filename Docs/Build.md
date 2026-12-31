# 从源码构建 ByePill

[返回首页](../README.md) · [使用指南](Guide.md) · [贡献说明](../CONTRIBUTING.md)

在装有 Xcode 的 Mac 上打开 `ByePill.xcodeproj`，选择共享方案 **ByePill** 和 **My Mac**。工程默认使用本机签名，无需选择开发团队。按 ⌘U 运行测试，按 ⌘R 运行主程序。Xcode 会一并构建和嵌入助手，无需单独运行它。

工程的最低启动版本为 macOS 15。低于 macOS 27.3 时，主按钮只说明系统版本要求，不会弹出文件授权面板。项目使用 SwiftUI 和 AppKit，已在 Apple Silicon、macOS 27.3、Xcode 27.3 上验证本机构建。

## 命令行构建

在项目根目录执行以下命令。命令使用本机临时签名，不需要开发者证书，不会改动工程里的签名设置。

```sh
xcodebuild -project ByePill.xcodeproj -scheme ByePill \
  -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath ./DerivedData build \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
```

成功后，主程序位于 `DerivedData/Build/Products/Release/ByePill.app`。本机临时签名仅适合自己测试。更换签名后可能需要重新授权。已有版本正在持续隐藏时，请先在原版本中恢复显示。

## 运行测试

```sh
xcodebuild -project ByePill.xcodeproj -scheme ByePill \
  -destination "platform=macOS,arch=$(uname -m)" \
  -parallel-testing-enabled NO -derivedDataPath ./DerivedData test \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
```

测试使用内存模拟和临时文件。真实系统授权、休眠唤醒、菜单栏图标显示和卸载前恢复需另行验证。

## 工程结构

| 目录 | 内容 |
| --- | --- |
| [App](../App) | 主窗口、文件授权、诊断快照、许可窗口和助手控制 |
| [Monitor](../Monitor) | 内置助手、系统事件处理和短提示 |
| [Shared](../Shared) | 主窗口示例与实际通知共用的胶囊视图 |
| [Core](../Core) | 偏好读写、撤销记录、菜单栏检测和状态判断 |
| [Core/NoLive](../Core/NoLive) | 从 NoLive 改编的 Objective-C 桥接代码 |
| [Tests](../Tests) | 隔离测试 |

主程序为 `com.maczhang.ByePill`，助手为 `com.maczhang.ByePill.Monitor`。工程已包含共享方案。只有重新生成工程时才需要 [XcodeGen](https://github.com/yonaskolb/XcodeGen)，配置见 [project.yml](../project.yml)。

仓库默认构建使用官方 App 图标，主窗口不包含频道头像和右上角的作者链接。MacZhang 打包的版本包含该入口。两者都保留帮助菜单与开源许可中的署名。

要核对 0.3.1（4）官方安装包的源码，请在 [GitHub Releases](https://github.com/MacZZhang/Byepill/releases) 中选择同版本的 `ByePill-Xcode.zip`。其中的 `OfficialBuild` 目录提供该版本的主窗口源码、随包致谢文件和构建说明。

## 打包和再分发

[打包脚本](../Scripts/package.sh) 使用工程的签名设置，从精简的源码包运行测试和构建，在 `outputs/` 下生成源码、App 和包含两者的合包，并核对主程序及助手内的许可文件。该脚本不执行 Developer ID 导出或 Apple 公证。

再分发时请保留 [LICENSE](../LICENSE)、[NOTICE](../NOTICE) 和 [CREDITS.txt](../CREDITS.txt)，注明修改及日期，并按 GPLv3 向接收者提供与二进制对应的完整源码，包括工程和构建脚本。发布自己的衍生版本须[更换官方图标](../BRANDING.md)。
