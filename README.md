# MiPad2Mac

面向小米平板9 Pro Max DP-in模式的macOS HID笔输入适配工具，使触控笔在Mac上实现精确坐标映射、点击与拖动，并为已获取Root权限的设备提供原生多指触控与悬浮触控键盘支持。

<p>
  <img src="assets/branding/mipad2mac-app-icon-v8.png" alt="MiPad2Mac图标" width="128">
</p>

显示画面沿用原有USB-C DisplayPort视频链路，MiPad2Mac仅在用户态处理HID输入，不采集画面，亦不安装内核扩展。

> **基于macOS 27开发，macOS 26暂未测试。** 最低部署目标为macOS 13。

## 功能概览

| 功能 | 说明 |
| --- | --- |
| 触控笔定位与点击 | 映射至目标显示器，支持单击、双击、三击、拖动、文本选区，以及自动或手动旋转与翻转 |
| 压感与倾斜输出 | 默认启用，已在macOS 27与Adobe Photoshop 2026实测验证，支持随时开关 |
| 应用输入模式 | 支持全局默认（浏览、指针、绘画）及按应用覆写例外；系统打开／保存文件窗格自动沿用全局默认 |
| 浏览与操作优化 | 浏览滚屏与惯性滑行、小型按钮与窗口控制按钮模糊吸附、双击／三击防抖、长按右键及防抖 |
| 多指触控（需Root权限） | 内存级临时解锁原生10指+触控笔组合HID（不修改`/odm`分区，重启自动还原），支持多指手势与可调笔手防误触时延 |
| 悬浮触控键盘 | 仅在手指或触控笔点击激活文本框时自动弹出，支持系统输入法联想、双击Shift锁定大写、符号页切换、顶部拖动定位与右下角自由缩放 |
| 笔杆虚拟按键 | 暂不支持（当前平板固件未通过USB HID向Mac上报笔杆捏合、双击或滑动事件） |

### 多指触控手势（需Root权限）

小米平板在DP-in模式下连接Mac时，系统默认因识别到Apple USB-PD标识而隐藏触摸屏描述符。设备具备Root权限并开启USB调试时，MiPad2Mac可在内存`tmpfs`中临时解锁原生多指+触控笔组合HID（不影响PD快充，平板重启自动还原）；未获取Root权限的设备仍可正常使用触控笔模式。

| 手势 | 行为 |
| --- | --- |
| 单指轻点与滑动 | 单击（含按钮模糊吸附）、浏览区滚屏与惯性滑行（滑行中轻触即停，继续滑动无缝衔接） |
| 单指长按 | 默认「范围选中与拖选」（按住约0.3秒后拖动框选文本或项目），可切换为右键菜单 |
| 双指滑动与轻点 | 全场景二维平滑滚屏（带惯性）／触发右键菜单 |
| 双指捏合与张开 | 自动聚焦平板屏目标窗口并执行缩放 |
| 三指手势 | 上滑进入调度中心、下滑显示App Exposé、左右滑切换桌面空间（可切换为「三指拖移」） |
| 四指／五指捏合与张开 | 捏合唤起启动台（运行LaunchOS时优先联动LaunchOS），张开显示桌面 |
| 笔手防误触 | 触控笔书写或绘画期间及离屏后的保护时延内（0ms–1.5秒可调，默认300ms）抑制手指输入，并忽略左右边缘握持触点 |

## 安装与配置

从[GitHub Releases](https://github.com/L245T/mipad2mac/releases/latest)下载DMG安装包及同名`.sha256`校验文件：

1. 将`MiPad2Mac.app`拖入「应用程序」文件夹，推出磁盘映像后从应用程序启动。
2. 使用支持视频与数据传输的USB-C线缆连接平板，并切换至DP-in扩展屏模式。
3. 首次运行若提示缺少权限，请按「权限检查」页指引在系统设置中分别启用**设备控制和数据访问**（早期系统称「辅助功能」）与**输入监控**，随后点击「重新检查」。
4. 所需权限齐全且识别到`MI DISPLAY`与受支持设备后，应用将自动接管输入。

> 升级版本后若系统权限开关已开启但仍提示未授权，请展开「权限检查」页下方指引：在系统设置中移除旧条目，再点击`+`重新添加当前位置的`MiPad2Mac.app`。

## 主要设置

- **设备与显示**：切换处理方式、管理目标显示器、旋转方向与画面翻转。
- **笔输入**：配置压感与倾斜、笔尖模糊触控（默认6逻辑点，0关闭）、双击／三击防抖及长按右键参数。
- **手指输入**：查看与管理Root多指解锁状态（检测到Root或原生多指通道后方可启用手指输入），配置多指手势与0ms–1.5秒笔手防误触保护时延。
- **实用工具**：开关通用惯性滚动与悬浮触控键盘，并通过连续缩放滑块（70%–150%，拖动实时预览）或键盘右下角把手调节面板尺寸。
- **应用输入模式**：设置全局默认模式（推荐「浏览」）及各应用独立例外；绘画软件（如Adobe Photoshop）设为「绘画」以获得即时落笔与压感倾斜。
- **窗口与后台运行**：关闭主窗口默认驻留菜单栏（`HID`）并隐藏Dock图标；未接平板且隐藏窗口时自动停止后台轮询与事件监听，便于系统进入节能休眠。

## 隐私与本地数据

- 全部输入处理均在本地完成，不上传报文、设备标识或诊断日志，无任何遥测。
- 应用配置存储于`~/Library/Preferences/org.mipad2mac.app.plist`，常规覆盖升级自动保留。
- 「测试监控与日志」默认关闭，开启后可执行15秒速率测试、事件到达验证及本地日志导出。
- 硬件协议分析与报文格式说明见[docs/DEVICE.md](docs/DEVICE.md)。

## 本地构建

环境要求：macOS与Xcode Command Line Tools（Swift 6.0+）：

```sh
bash scripts/test.sh
bash scripts/build-app.sh
open dist/MiPad2Mac.app
```

- `Sources/MiPadCore`：HID描述符校验、坐标映射、多指手势引擎与核心状态机
- `Sources/MiPad2Mac`：AppKit/SwiftUI界面、HID接入、系统事件输出、悬浮键盘与Root检测
- `Tests/`：核心单元测试

延伸文档见[docs/UI.md](docs/UI.md)、[docs/PEN-NAVIGATION.md](docs/PEN-NAVIGATION.md)、[docs/PUBLISHING.md](docs/PUBLISHING.md)与[CHANGELOG.md](CHANGELOG.md)。

## 开源许可与致谢

本项目基于MIT许可证开源，与Xiaomi或Apple无隶属关系。

Coding致谢：感谢**ChatGPT**与**Gemini**在协议逆向、多指触控引擎实现与日常开发中的技术支持。

## 赞助

如本项目对你有所帮助，欢迎自愿赞助支持（点击图片可查看原图）：

<table>
  <tr><th align="center">微信</th><th align="center">支付宝</th></tr>
  <tr>
    <td align="center"><a href="assets/sponsor/wechat.png"><img src="assets/sponsor/wechat.png" alt="微信赞助收款二维码" width="260"></a></td>
    <td align="center"><a href="assets/sponsor/alipay.jpg"><img src="assets/sponsor/alipay.jpg" alt="支付宝赞助收款二维码" width="260"></a></td>
  </tr>
</table>

Powered by GPT-6 Astra
