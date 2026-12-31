<p align="center">
  <img src="Docs/AppIcon.png" width="88" height="88" alt="ByePill 图标">
</p>

<h1 align="center">胶囊拜拜 · ByePill</h1>

<p align="center">
  收起 macOS 27.3 菜单栏里的「系统与 App 保护覆盖」胶囊。<br>
  想知道刚才是哪个 App 触发了提示？打开「3 秒提示」就能短暂看到它的名字。
</p>

<p align="center">
  <a href="#怎么用">下载与安装</a> ·
  <a href="Docs/Guide.md">使用指南</a> ·
  <a href="CONTRIBUTING.md">反馈与贡献</a> ·
  <a href="https://maczhang.com/">by MacZhang</a>
</p>

<p align="center">
  <a href="Docs/Before.png"><img src="Docs/Before.png" width="600" alt="隐藏前，菜单栏显示蓝色胶囊，主窗口显示「一键隐藏」"></a>
</p>

> **收起提示后，其他 App 已获得的控制权限依然有效。** 如果你不认识某个来源，建议先在「系统设置 → 隐私与安全性」里核对它的权限。

## 怎么用

### 下载与安装

**推荐直接安装。** 前往 [GitHub Releases](https://github.com/MacZZhang/Byepill/releases)，在最新版本的 **Assets** 下下载 `.dmg` 文件。安装包内的 App 已通过 Developer ID 签名和 Apple 公证。也可以在 [MacZhang.com 软件库](https://maczhang.com/library.html) 搜索「胶囊拜拜」，若尚未同步，请从 GitHub 下载。

打开 DMG，将「胶囊拜拜」拖到「应用程序」文件夹，再从「应用程序」中打开它。

**从源码编译。** 在仓库首页选择 **Code → Download ZIP**，解压后按[构建说明](Docs/Build.md)用 Xcode 编译。自行编译的版本不显示官方版截图右上角的署名和头像。

### 开启隐藏

隐藏功能从 **macOS 27.3** 开始可用，后续系统版本的兼容性取决于 Apple 是否调整相关设置。

1. 在主窗口点 **一键隐藏**。想先看看会处理哪些 App，可以选「操作 → 仅授权并查看…」。
2. 按提示依次允许访问 `com.apple.universalaccess.plist` 文件和控制中心的 `Preferences` 文件夹。[查看两次授权的用途](Docs/Guide.md#首次授权)
3. 确认菜单栏里的胶囊已收起，主按钮变为「恢复显示」。这时可以关掉主窗口，内置助手会在本次登录期间继续处理新增提示。

<p align="center">
  <a href="Docs/After.png"><img src="Docs/After.png" width="600" alt="隐藏生效后，窗口显示「实时活动已收起」，主按钮变为「恢复显示」"></a>
  <br>
  <sub>隐藏生效后的官方版窗口。「示例 App」是 3 秒提示的预览。</sub>
</p>

| 想要的效果 | 怎么做 |
| --- | --- |
| 有新来源时短暂提醒我 | 保留默认开启的「3 秒提示」。关闭它也能继续隐藏系统胶囊。 |
| 只隐藏某个 App | 有多个可选来源且尚未开始隐藏时，在「操作」菜单选择「仅隐藏指定 App 的提示及小图标」。 |
| 查看哪些 App 正在活动 | 打开「操作 → 查看当前设置…」，也能核对菜单栏小图标的显示状态。 |
| 停止助手，恢复提示 | 点「恢复显示」。若出现「核对并恢复」，先检查清单。 |

## 恢复与卸载

**卸载前先恢复显示。** 确认助手已经停止后，选择「操作 → 移除本地授权记录…」，再删除 App。直接删除 App 会留下已修改的显示设置。

日常恢复请选「恢复显示」。**「重置全部隐藏项为系统默认…」会影响旧版或其他工具隐藏的项目**，也可能清除确认期间新增的隐藏项。部分菜单栏图标偏好无法保证恢复到原值。[查看已知限制和恢复方法](Docs/Guide.md#恢复与已知限制)

## 遇到问题

请先搜索已有的 Issues。新建 Issue 时，写明系统版本、复现步骤、预期和实际结果。可以附上「操作 → 查看诊断信息… → 复制摘要」的内容，提交前请检查隐私信息。[反馈示例与 Pull Request 指南](CONTRIBUTING.md)

## 许可与致谢

ByePill 采用 [GPL-3.0-only](LICENSE)。感谢 [syscl 和 NoLive 贡献者](https://github.com/syscl/NoLive)。本项目使用并修改了 NoLive v26.12.21 的部分代码，详见 [NOTICE](NOTICE) 和 [修改记录](CREDITS.txt)。

源码包含官方图标。自用、测试、向原项目贡献代码及原样再分发时可以保留。**发布自己的衍生版本时请更换图标**，可直接使用随附的[通用图标](ArtworkSource/ForkIcon.icns)。详见[图标使用说明](BRANDING.md)。
