<div align="center">
   <img width="217" height="217" src="./screenshots/livecontainer_icon.png" alt="Logo">
</div>
   

<div align="center">
  <h1><b>LiveContainer</b></h1>
  <p><i>一个无需真正安装即可运行 iOS 应用的启动器！</i></p>
</div>
<h6 align="center">

Crowdin 项目：[![Crowdin](https://badges.crowdin.net/livecontainer/localized.svg)](https://crowdin.com/project/livecontainer) &nbsp;| &nbsp; 文档：[livecontainer.github.io](https://livecontainer.github.io/docs/intro)

# LiveContainer

- LiveContainer 是一个应用启动器（不是模拟器，也不是虚拟机），可以让你在它内部运行 iOS 应用。
- 只需一个应用和一个 App ID，即可安装无限个应用（免费开发者账号的 3 个应用 / 10 个 App ID 限制在这里不适用）。同一个应用还可以安装多个版本，并拥有多个数据容器。
- （iOS 26 以下）当 JIT 可用时，代码签名会被完全绕过，安装前无需给应用签名。否则，你的应用会使用与 LiveContainer 相同的证书签名。

> [!CAUTION]
> **关于第三方构建的 LiveContainer 的重要提醒**
>
> 我们最近注意到市面上出现了一些闭源的第三方 LiveContainer 构建。请注意，你的所有应用都安装在 LiveContainer 内部，这意味着这些第三方构建**可以完全访问你的数据，包括钥匙串条目、登录凭据等敏感信息**。
> 
> 此外请注意，我们不为这些第三方构建的任何问题提供支持。


# 安装
**LiveContainer 分为独立版和内置 SideStore 版。[请在此阅读安装指南](https://livecontainer.github.io/docs/installation)**

如果遇到问题，请[在此阅读常见问题](https://livecontainer.github.io/docs/faq)

### 独立版
<table>
<tr>
<td>
稳定版
</td>
<td>
<a href="https://stikstore.app/altdirect/?url=https://github.com/Jonny-Zhou/LiveContainer/releases/download/nightly/apps_nightly.json&exclude=livecontainer" target="_blank">
   <img src="https://raw.githubusercontent.com/StikStore/altdirect/refs/heads/main/assets/png/AltSource_Blue.png" alt="添加软件源" width="200"/>
</a>
</td>
<td>
<a href="https://github.com/Jonny-Zhou/LiveContainer/releases/download/nightly/LiveContainer.ipa" target="_blank">
   <img src="https://raw.githubusercontent.com/StikStore/altdirect/refs/heads/main/assets/png/Download_Blue.png" alt="下载 .ipa" width="200"/>
</a>
</td>
</tr>
</table>

### LiveContainer+SideStore（二合一版）
<a href="https://stikstore.app/altdirect/?url=https://github.com/Jonny-Zhou/LiveContainer/releases/download/1.0/apps_ss_lc.json&exclude=livecontainer" target="_blank"><img src="https://raw.githubusercontent.com/StikStore/altdirect/refs/heads/main/assets/png/AltSource_Blue.png" alt="添加软件源" width="200" /></a>
<a href="https://github.com/Jonny-Zhou/LiveContainer/releases/download/nightly/LiveContainer+SideStore.ipa" target="_blank"><img src="https://raw.githubusercontent.com/StikStore/altdirect/refs/heads/main/assets/png/Download_Blue.png" alt="下载 .ipa" width="200" /></a>


## 系统要求

- iOS/iPadOS 15+
   + 多任务需要 iOS/iPadOS 16.0+
- AltStore 2.0+ / SideStore 0.6.0+


# 功能与指南

### 安装应用
- 打开 LiveContainer，点击右上角的加号图标，选择 IPA 文件进行安装。
- 选择你想在下次启动时打开的应用。
- 长按应用可以管理它。

### [将应用添加到主屏幕](https://livecontainer.github.io/docs/guides/add-to-home-screen)

### [多个 LiveContainer](https://livecontainer.github.io/docs/guides/multiple-livecontainers)
使用多个 LiveContainer 可以同时运行多个不同的应用，并且多个 LiveContainer 之间的数据传输*几乎*无缝。

### [多任务](https://livecontainer.github.io/docs/guides/multitask)
你现在可以在应用内的虚拟窗口中同时启动多个应用。这些窗口可以调整大小、缩放，甚至可以使用原生画中画（PiP）功能显示。在 iPad 上，应用可以在原生窗口模式下运行，每个应用显示在独立的系统窗口中。如果你愿意，还可以在设置中选择默认以多任务模式运行应用。

要使用多任务，按住应用横幅并点击**「多任务」**。你也可以在设置中将多任务设为默认启动模式。

>[!Note]
>1. 要使用多任务，请确保通过 SideStore/AltStore 安装时选择**「保留应用扩展」**。  
>2. 如果想为多任务应用启用 JIT，你需要一个支持按 PID 附加的 JIT 启用工具。（StikDebug）

### [JIT 支持](https://livecontainer.github.io/docs/guides/jit-support)
### [安装外部模块](https://livecontainer.github.io/docs/guides/tweaks)
### [多个容器/外部容器](https://livecontainer.github.io/docs/guides/containers-and-external-data)
### [隐藏应用](https://livecontainer.github.io/docs/guides/lock-app)

### 修复文件选择器与本地通知
某些应用在 LiveContainer 中可能会遇到文件选择器问题，或无法申请通知权限。要解决这些问题，请在应用专属设置中相应启用「修复文件选择器」和「修复本地通知」。

### 「在应用中打开」支持
- 你只需通过 iOS 原生分享菜单分享一个链接或文件，在分享菜单中选择 LiveContainer，LiveContainer 就会询问你想在哪个应用中打开该链接/文件。
- 此外，你还可以点击「应用」标签页右上角的链接图标并输入链接。LiveContainer 会检测合适的应用，并询问你是否要启动它。

## 兼容性
遗憾的是，并非所有应用都能在 LiveContainer 中运行，所以我们维护了一个[兼容性列表](https://github.com/LiveContainer/LiveContainer/labels/compatibility)，用来说明哪些应用存在问题。如果应用不在这个列表中，那么它很可能可以运行。不过，如果它无法运行，请[提交一个 issue](https://github.com/LiveContainer/LiveContainer/issues/new/choose) 说明情况。

## 构建
打开 Xcode，将 `xcconfigs/Global.xcconfig` 中的 `DEVELOPMENT_TEAM[config=Debug]` 改为你的团队 ID，然后编译。

## 项目结构
### 主可执行文件
- LiveContainer 的核心
- 包含设置客体环境和加载客体应用的逻辑。
- 如果没有选中应用，它会加载 LiveContainerSwiftUI。

### LiveContainerSwiftUI
- LiveContainerUI 的 SwiftUI 重写版（由 [@hugeBlack](https://github.com/hugeBlack) 完成）
- 多语言支持的语言文件 `Localizable.xcstrings` 位于此处。想帮助我们翻译 LiveContainer，请访问[我们的 Crowdin 项目](https://crowdin.com/project/livecontainer)

### MultitaskSupport
- 包含多任务功能的实现。
- 基于 [FrontBoardAppLauncher](https://github.com/khanhduytran0/FrontBoardAppLauncher)

### SideStore
- SideStore 应用刷新集成的支持代码

### TweakLoader
- 一个简单的模块注入器，负责加载 CydiaSubstrate 并加载模块。
- 会注入到你在 LiveContainer 中安装的每一个应用。

### codesign
- 使用 Apple 的 Security.framework 在设备上为应用和模块签名。

## 工作原理

### 修补客体可执行文件
- 修补 `__PAGEZERO` 段：
  + 将 `vmaddr` 改为 `0xFFFFC000`（`0x100000000 - 0x4000`）
  + 将 `vmsize` 改为 `0x4000`
- 将 `MH_EXECUTE` 改为 `MH_DYLIB`。
- 注入一条加载命令来加载 `TweakLoader.dylib`

### 修补 `@executable_path`
- Hook `dyld4::APIs::_NSGetExecutablePath`
- 调用 `_NSGetExecutablePath`
- 替换 `config.process.mainExecutablePath`
  - 使用 `dyld4::APIs` 实例（作为第一个参数传入）计算 `config.process.mainExecutablePath` 的地址
  - 使用 `builtin_vm_protect` 或 TPRO 解锁使其可写
  - 将地址替换为一个我们可控的地址
- 恢复原始的 `dyld4::APIs::_NSGetExecutablePath`

> 旧方法
>- 使用无效的缓冲区指针调用 `_NSGetExecutablePath` -> SIGSEGV
>- 使用一些[魔法操作](https://github.com/khanhduytran0/LiveContainer/blob/5ef1e6a/main.m#L74-L115)覆写 executable_path 的内容。

### 修补 `NSBundle.mainBundle`
- 此属性会被覆写为客体应用的 bundle。

### 绕过库验证
- JIT 是可选的，用于绕过代码签名。在无 JIT 模式下，所有可执行文件都会被签名，因此此项不适用。
- 源自 [Restoring Dyld Memory Loading](https://blog.xpnsec.com/restoring-dyld-memory-loading)

### dlopen 可执行文件
- 使用 `dlopen` 加载客体应用的可执行文件
- TweakLoader 加载所选文件夹中的所有模块
- 找到入口点
- 跳转到入口点
- 客体应用的入口点调用 `UIApplicationMain`，像其他 iOS 应用一样启动。

### 多账号支持与钥匙串半隔离
[entitlements.xml](./entitlements.xml) 中创建了 128 个钥匙串访问组，LiveContainer 会随机将它们分配给同一应用的每个容器。因此你可以创建 128 个拥有不同钥匙串访问组的容器。

## 限制
- 客体应用的权限（entitlements）不会应用到宿主应用。这不是大问题，因为侧载应用只需要基本权限。
- 应用权限是全局应用的。
- 客体应用容器没有沙盒隔离。这意味着一个客体应用可以访问其他客体应用的数据。
- 不支持应用扩展。它们无法注册，因为：LiveContainer 处于沙盒中、SpringBoard 不知道 LiveContainer 中安装了哪些应用，而且它们会占用 App ID。
- 多任务可以通过多个 LiveContainer 和多任务功能实现。不过，虽然我们修复了 iPadOS 上的实体键盘输入问题（https://github.com/LiveContainer/LiveContainer/issues/524），但 iPhone 镜像使用了不同的检测，仍然会破坏它（https://github.com/LiveContainer/LiveContainer/issues/793）。
- 远程推送通知将无法工作
- 查询自定义 URL 方案可能无法工作（?）

## 待办
- 使用 ChOma 代替自定义 MachO 解析器

## 许可证
[GNU Affero 通用公共许可证 v3.0](https://github.com/LiveContainer/LiveContainer/blob/main/LICENSE)

## 致谢
- [xpn 的博客文章：Restoring Dyld Memory Loading](https://blog.xpnsec.com/restoring-dyld-memory-loading)
- [LinusHenze 的 CFastFind](https://github.com/pinauten/PatchfinderUtils/blob/master/Sources/CFastFind/CFastFind.c)：[MIT 许可证](https://github.com/pinauten/PatchfinderUtils/blob/master/LICENSE)
- [litehook](https://github.com/opa334/litehook)：[MIT 许可证](https://github.com/opa334/litehook/blob/main/LICENSE)
- [@haxi0](https://github.com/haxi0) 与 [@m1337v](https://github.com/m1337v) 提供的图标
- [@Vishram1123](https://github.com/Vishram1123) 提供的最初的快捷指令实现。
- [@hugeBlack](https://github.com/hugeBlack) 的 SwiftUI 贡献
- [@Staubgeborener](https://github.com/Staubgeborener) 的 AltStore/SideStore 软件源自动更新器
- [@fkunn1326](https://github.com/fkunn1326) 改进的应用隐藏功能
- [@slds1](https://github.com/slds1) 的动态颜色功能
- [@Vishram1123](https://github.com/Vishram1123) 的 iOS 26+ JIT 脚本支持
- [@StephenDev0](https://github.com/StephenDev0) 的 AltStore 软件源支持
- [@SideStore](https://github.com/SideStore) 的 P12 解析代码
- [@claration](https://github.com/claration) 最初的 Security.framework 签名实现
