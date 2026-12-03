<img src="assets/logo.png" width="88" height="88" alt="无线设备电量监控" />

# 无线设备电量监控 · macOS

在菜单栏查看鼠标、键盘、耳机和手柄的电量。展开面板可查看连接方式、读数精度和暂无读数的原因。支持 macOS 13 或更新版本，通用安装包同时适用于 Apple 芯片与 Intel Mac。

[下载最新版 macOS 安装包](https://github.com/JuuWaii/Wireless-Device-Battery-Monitor/releases/latest) · [设备兼容性](macos/VALIDATION.md) · [本地构建](macos/README.md)

此 macOS 分支由 JuuWaii 独立维护，原项目作者为 ZGMFX01A。Windows 版由原项目维护。[原版 Windows 说明](README.windows.md) · [原版 Windows 下载](https://github.com/ZGMFX01A/Wireless-Device-Battery-Monitor/releases)

## 功能亮点

- **在菜单栏同时看多台设备。** 设备卡片的图钉可切换单台显示。设置可调整鼠标、键盘、蓝牙、耳机或最低电量优先，并选择胶囊、竖条、纯数字或圆环样式。
- **查看设备和上次读数。** 面板显示连接方式及更新时间，可修改设备名称、图标和颜色。保留的历史读数会明确标注，实时恢复后自动替换。
- **按自己的习惯显示和提醒。** 设置提供明暗主题、透明度、轮询间隔和低电量阈值。系统允许通知后，有效读数低于阈值时可提醒。

## 界面预览

下图使用应用内的演示设备和内存设置。

<table>
  <tr><th>设备面板</th><th>设置</th></tr>
  <tr>
    <td valign="top"><img src="macos/Documentation/Images/panel.png" width="350" alt="macOS 设备面板，显示演示鼠标和键盘电量" /></td>
    <td valign="top"><img src="macos/Documentation/Images/settings.png" width="480" alt="macOS 设置窗口，显示菜单栏样式、主题和提醒选项" /></td>
  </tr>
</table>

## 安装与更新

1. 在本 fork 的 Releases 中打开最新的 `macos-v<版本>` 发布，下载 `Wireless-Device-Battery-Monitor-macOS-<版本>-universal.dmg` 和 `SHA256SUMS`。如果发布页尚无对应资产，可以按[本地构建说明](macos/README.md)生成 App。
2. 将两个文件放在同一文件夹，在终端进入该文件夹并运行 `shasum -a 256 -c SHA256SUMS`，核对 DMG 的结果为 `OK`。
3. 打开 DMG，将 **无线设备电量监控** 拖入 **应用程序（Applications）**，再从应用程序打开。菜单栏外设图标出现后，点击它查看设备。
4. 发布包使用临时签名，未经过 Apple 公证。系统拦截时，先核对下载来源和校验值，再按 macOS 的安全提示决定是否允许打开。
5. 当前发布渠道使用 DMG 手动更新。退出运行中的旧版本，再用新版 DMG 中的 App 替换 **应用程序** 内的旧 App。设置里的更新检查指向本 fork。

## 使用

- **刷新**重读已知设备。插接新设备或查找键盘时，点**重新扫描**。添加蓝牙设备时，先在 macOS 完成配对，再从面板中选取已连接的设备。
- **设置 → 登录时打开**为可选项。系统如要求批准，可从设置中的入口打开 **登录项与扩展**。启用并获准后，Mac 重启并登录用户账户时会自动启动。运行中的应用在解锁和电脑唤醒后会自动恢复监测；选择退出会结束本次会话中的应用。
- **读数**中，`≈` 表示档位或估算，`mV` 表示原始电压，`—` 表示暂无有效读数。本机已通过 LIGHTSPEED 接收器实测 Logitech G304；其他型号按[兼容性清单](macos/VALIDATION.md)区分真机与回放。
- **权限**按功能选用。BLE 读取使用系统蓝牙授权，提醒使用通知授权，部分 HID 通道受系统输入监控限制。主动兼容探测默认关闭，只有用户明确启用才可用于已确认的设备与接口。

## 常见问题

**设备有显示，但电量是 `—`？** 连接存在时，设备仍可能休眠、未发布电量或缺少对应的读取协议。唤醒设备后可用手动刷新重读。型号和连接方式见[兼容性清单](macos/VALIDATION.md)。

**为什么是 `≈90%` 或只显示毫伏？** 部分协议只报告档位，有些只提供电压。面板保留来源支持的精度。

**菜单栏项目太多？** 在卡片上取消显示，或在设置中调整优先级与样式。菜单栏右键菜单提供批量清除或恢复显示。

**登录自动启动没有生效？** 确认 App 已在「应用程序」中，再检查应用内「登录时打开」和系统的「登录项与扩展」。如果 macOS 显示待批准，请从系统设置完成批准。

## 源码与许可

| 位置 | 用途 |
| --- | --- |
| [`macos/`](macos/) | Swift/AppKit 应用、构建与打包脚本、设备回放和兼容性记录 |
| [`assets/`](assets/) 与 [`src/ui/strings.rs`](src/ui/strings.rs) | 两个平台共享的图标与三语文案 |
| [`src/`](src/)、[`Cargo.toml`](Cargo.toml) 与 [`site/`](site/) | 原版 Windows 代码、构建入口与网站 |
| [Windows 文档](README.windows.md) | 原版安装和设备说明，也提供 [English](README.en.md) 与 [Русский](README.ru.md) |

原有许可证和实际复用材料的出处随源代码与 App 提供，仅限个人学习与非商业使用。[原许可证](LICENSE) · [第三方声明](macos/THIRD-PARTY-NOTICES)
