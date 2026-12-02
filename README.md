# Agent Clicker · 给 AI 换个台 📺

按下 Netflix，Grok Bot 来了。按下 YouTube，Codex 还在刚才那段对话里等你。

Agent Clicker 把一把 **Chromecast Voice Remote** 变成 Mac 上的 AI 遥控器。你可以在 Codex、Dot、Grok Bot 和 Muse 之间换台，把一个助理的回答递给另一个，也可以拿起遥控器和 Dot 通话。

<img align="right" src="Resources/RemoteImages/chromecast-voice-remote.png" width="95" alt="Chromecast 语音遥控器，圆盘下方排列着 Home、YouTube 和 Netflix 等按键">

## 把同一个问题递给第二个脑袋

假设 Codex 刚写完一个方案，你想找人挑挑毛病。

1. **长按圆盘 →**，复制刚才的回复。
2. **按 Home** 进入 Dot。点进输入框，**长按圆盘 ←** 粘贴。
3. 补一句「如果这个方案明天就失败，最可能是哪一步？」按圆心发送。
4. **按 YouTube** 回到原来的 Codex 对话，把值得讨论的意见带回去。

回复太长？**长按圆心**进入阅读模式。上下键每次滚动约三分之二屏，保留几行上下文。再按圆心就能继续打字。

## 遥控器上的字，现在这样读

| 实体键 | 短按 | 长按后松手 |
|---|---|---|
| YouTube / Home | 回到 Codex 原对话 / 打开「你的 Dot」 | — |
| Netflix / 静音 | 切到 Grok Bot / Muse | 静音键切换 Mac 扬声器静音 |
| 彩色语音键 | Codex → Dot → Grok Bot → Muse，循环换台 | 呼叫 Dot；发起呼叫 10 秒后可再长按挂断 |
| 圆盘左 / 右 | 左移 / 右移 | 左键粘贴 / 右键复制最近回复 |
| 圆盘上 / 下 | 移动光标或菜单选项；阅读模式下翻动回复 | — |
| 圆心 | 回车；阅读模式下退出 | 进入阅读模式 |
| 返回 ← | 向左删除一个字符或删除选区 | Esc |
| 侧面 ＋ / － | 调节 Mac 音量 | — |
| 底部信源 / 电源 | 切换 Mac 应用 / 显示桌面 | — |

普通键按住约半秒，语音键按住约一秒。复制回复依赖当前助理提供可识别的复制按钮。可以在 vRemoter 的「按键映射」里调整短按动作。[完整按键速查表](docs/按键速查表.md)

## 在自己的 Mac 上跑起来

实机验证用的是 Google Chromecast Voice Remote（蓝牙设备标识 `18D1:9450`，固件 `22.2`）。准备一台 Mac、Xcode 或 Command Line Tools，以及你想控制的桌面助理。Dot 使用 Codex 桌面应用内的「你的 Dot」入口。按应用使用虚拟麦克风时自动开启蓝牙收音，需要 macOS 14.2 或更新版本。

```sh
git clone https://github.com/TaiLaiCai/agent-clicker.git
cd agent-clicker
./Scripts/run-self-tests.sh
./Scripts/package-app.sh
mkdir -p "$HOME/Applications"
ditto dist/build/vRemote.app "$HOME/Applications/Agent Clicker.app"
open "$HOME/Applications/Agent Clicker.app"
```

1. **配对。** 在 Mac 的蓝牙设置里连接遥控器。需要进入配对时，同时按住遥控器上的「返回 + Home」直到指示灯闪烁。
2. **授权。** 在「隐私与安全性」里给应用开启「辅助功能」和「输入监控」。启用语音时，再允许蓝牙和麦克风。应用沿用 vRemoter 的标识，设置页可能显示 **vRemoter**。如果已安装原版，请先退出原版，两份应用共用映射偏好设置。
3. **试一个键。** 先打开一段 Codex 对话，按 Home 去 Dot，再按 YouTube 返回。Grok Bot 和 Muse 的入口按本机实测的应用标识匹配；其他发行版可在源码中调整。[应用切换实现](Sources/vRemote/AgentChatNavigation.swift)

### 只有语音键有反应？

这把实测遥控器向 macOS 声明普通键报告长 **2 字节**，但单按 YouTube 时只发 **1 字节**（`0E`），松手发 `00`。语音键走另一条蓝牙通道，所以会出现「能叫 Dot，却打不开 Codex」的现象。

遇到这种情况，可以启用短报告兼容模式。它从本机蓝牙调试日志中识别已连接遥控器的按键。描述文件会让整个蓝牙子系统显示未脱敏字段，范围也包括其他蓝牙设备。先审阅文件，再决定是否安装。[查看描述文件](Profiles/vRemoter-Chromecast.mobileconfig)

```sh
open Profiles/vRemoter-Chromecast.mobileconfig
# 在「系统设置 → 通用 → 设备管理」确认安装后执行
defaults write local.simaqingfeng.vRemote chromecastShortReports -bool true
```

从菜单栏退出并重新打开应用。要关闭兼容模式，把上面命令的 `true` 改为 `false`，重开应用，并在「设备管理」里移除该描述文件。

### 想对着遥控器说话？

按键切换可以独立使用。要让应用收到遥控器麦克风的声音，另行安装上游的 `vRemoteDriver.driver`，然后在 macOS「声音 → 输入」选择 **vRemoteDr 2ch**。已有驱动时可直接选用。上游 PKG 同时包含原版 App 和驱动；安装后请启动这里构建的 Agent Clicker。[上游安装包说明](https://github.com/VincentKingHsu/vRemoter#readme) · [驱动构建说明](Driver/README.md)

信号路径是 **遥控器麦克风 → 蓝牙 → Agent Clicker → vRemoteDr 2ch → 使用麦克风的应用**。声音设置会把虚拟设备标成「USB」。想确认声音来自手里的遥控器，可以在混音面板关闭 MacBook 麦克风，只保留遥控器输入，对着它说句话，看输入电平是否跳动。

## 站在谁的肩膀上

本项目基于 Sima Qingfeng 的 **vRemoter**，在其 HID 按键映射和蓝牙音频桥接基础上加入了助理切换、原对话恢复、跨助理复制粘贴和 Dot 通话。短报告兼容方案参考了 Remote Buddy 对不同遥控器批次的研究。[上游源码基线](https://github.com/VincentKingHsu/vRemoter/tree/a582c1ac82e578cd214d84fd04e0595f9a009c8c) · [短报告研究](https://github.com/zfdang/remote-buddy/blob/main/docs/g9n9n-btleserver-log-recovery-design.md)

应用源码采用 MIT 许可证。可选音频驱动基于 BlackHole，适用 GPLv3；本仓库提供构建脚本，驱动二进制单独获取。[许可证](LICENSE) · [第三方声明](THIRD_PARTY_NOTICES.md)
