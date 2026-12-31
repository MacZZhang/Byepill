# ByePill 官方图标使用说明

ByePill 的官方图标为蓝底，左侧是带有叠层图案的黑色半胶囊，右侧是虚线轮廓。它用于识别 MacZhang 发布的 ByePill。原项目的公开源码默认包含[这枚图标](Resources/AppIcon.icns)。

| 使用场景 | 图标处理 |
| --- | --- |
| 克隆仓库、编译原版、本地修改和测试 | 可以保留官方图标 |
| 为原项目创建 Fork、提交 Pull Request | 可以保留官方图标 |
| 按 GPLv3 原样再分发 ByePill | 可以保留官方图标 |
| 基于 ByePill 推出自己的版本，包括免费发布 | 必须更换图标。不得将官方图标用作自己产品的标识，也不得暗示该版本由 MacZhang 发布或背书 |

## 如何更换图标

将自己的 ICNS 文件放到 `Resources/AppIcon.icns`。也可以在自己的分支中从项目根目录执行以下命令，使用随附的[通用图标](ArtworkSource/ForkIcon.icns)。通用图标和[可编辑源文件](ArtworkSource/ForkIcon.svg)均按 GPL-3.0-only 提供，可用于衍生版本。

```sh
cp ArtworkSource/ForkIcon.icns Resources/AppIcon.icns
```

重新构建并检查 App 图标。请保留原有版权、许可和上游署名，清楚标注自己的修改及日期。

## 适用范围

根据 [GPLv3 第 7 条 (c)、(e)](https://www.gnu.org/licenses/gpl-3.0.html#section7)，请明确区分衍生版本与原版。本项目不授予将 ByePill 官方图标用作你方产品标识的商标使用权。此说明不限制 [GPL-3.0-only](LICENSE) 授予的运行、复制、修改及再分发权利，也不限制法律允许的指称性使用。

## Official icon policy

The source distribution includes the official ByePill app icon. You may keep it when building the original project, testing changes locally, contributing through a fork or pull request, or redistributing unchanged copies under the GPL.

**When releasing your own derivative, including a free release, replace the app icon.** Do not use the official ByePill icon to identify your product or imply that MacZhang published or endorsed it. Use your own ICNS file or the generic icon provided above.

Under GPLv3 sections 7(c) and 7(e), clearly distinguish modified versions from the original. No trademark rights are granted to use the official icon as your product's brand. This policy preserves the rights granted by GPL-3.0-only and any referential use permitted by law.
