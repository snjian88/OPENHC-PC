# OPENHC-PC

> [English README](README.en.md)

> 在 Windows 电脑上模拟 HiCar 车机（车机端），把手机 HiCar 投到 PC 上，用鼠标、键盘直接操作手机应用。
>
> A Windows HiCar **car-head-unit simulator**: mirrors your phone's HiCar to your PC and lets you operate phone apps with a mouse and keyboard.

基于 OpenHC 0.3.2 的协议栈（GPL-3.0-only）构建。0.3.2 出自社区维护分支 [LinkeZhang/OpenHC](https://github.com/LinkeZhang/OpenHC)，上游原创项目为 [gcbond/openhc](https://github.com/gcbond/openhc)。本仓库提供 Windows 端宿主：
蓝牙 RFCOMM 服务端/客户端、Wi-Fi 组网、投屏渲染、音频播放、中文输入、以及一套 PowerShell + C# 的 GUI。

---

## 功能

### 已实机验证

- 手机 HiCar 扫码连接（蓝牙控制通道 → 认证 → Wi-Fi 数据通道 → DMSDP → HiSight 投屏）
- 投屏画面实时显示（1280×720，H.264 经 ffmpeg 解码渲染到自绘窗口）
- **鼠标操作**：点击 / 拖动 / 滚轮滑动，坐标映射到手机触摸
- **键盘输入**：PC 键盘 → 点击手机软键盘（经过手机输入法，可打中文拼音并用 F1~F10 选候选）
- **音频转发**：手机声音从电脑播放（48kHz/2ch/16bit PCM，ffplay 播放），支持静音
- 精简模式 / 完整模式自动切换、全屏（F11）、截图
- 断线自动重建会话（二维码自动重新生成）
- 设置持久化（音量、输入模式、窗口大小、日志保留数）

### 实验性 / 未完成

- **免扫码回连**：已实现 SDP 通道查询 + 通道扫描 + 缓存，但真实成功率依赖手机 HiCar 状态（未稳定验证）
- **BLE 广播自动发现**（手机自己发现车机）：广播载荷已按上游规范发出（FDEE Service Data + GATT），但手机端未响应发现，**未实现成功**
- 分辨率自适应：收到 `VideoNegotiated(WxH)` 会切换面板与软键盘坐标，未在真机换分辨率场景验证
- AAC 音频：手机若改发 AAC 暂不支持（当前走 PCM）

---

## 原理

```
手机 HiCar ──蓝牙 RFCOMM──> Windows (本程序)
  控制通道 FE35：握手（加密 Nearby 帧）
  认证子通道 FE36：PAKE 认证，得到 16 字节会话密钥
  数据通道协商：车机声明 Wi-Fi 能力 → 下发连接串（同网段模式）
手机加入同一 Wi-Fi ──TCP──> 车机
  DMSDP 设备会话 + HiSight 投屏（H.264/音频）
      │
      ├─ H.264 → ffmpeg 解码为原始帧 → 自绘窗口（可点击/拖动）
      └─ PCM   → ffplay 播放 + 落盘 data/audio.pcm
```

- 协议栈用上游 OpenHC 的 `core:*` jar（JVM），由 `tools/WirelessBridge.java` 驱动
- Windows 侧蓝牙用 Win32 sockets（`AF_BTH` + RFCOMM/SDP），通过内联 C# 调用
- GUI 用 PowerShell + WinForms，C# 类型编译后缓存在 `tools/bin/*.dll` 加速启动

---

## 环境要求

- Windows 10/11 x64
- 支持经典蓝牙（RFCOMM）的蓝牙适配器（Intel AX 系列实测可用）
- **JDK 17**（运行协议桥）
- **FFmpeg 9.x**（需要 `ffmpeg.exe` 和 `ffplay.exe`）
- PowerShell 5.1（系统自带）

## 准备依赖（首次）

本仓库**不包含**二进制 jar、ffmpeg、以及身份文件，需自行准备：

### 1) 上游协议栈 jar

克隆 OpenHC 社区维护分支（本项目使用的 0.3.2 对应 tag `v-0.3.2-android6-v402`），构建桌面工具依赖：

```bash
git clone https://github.com/LinkeZhang/OpenHC.git
cd OpenHC
git checkout v-0.3.2-android6-v402
./gradlew :tools:desktop:installDist
```

把 `tools/desktop/build/install/openhc-desktop/lib/*.jar` 放到本仓库：

```
build-jvm/tools/desktop/build/install/openhc-desktop/lib/
```

或设置环境变量 `OPENHC_LIB_DIR` 指向该 lib 目录。

### 2) 身份文件

需要一份 `openhc-identity.json`（连接参数：车型编号、Nearby 密钥材料、认证服务身份等，**上游不随源码发布**）。
格式见 [`docs/identity.example.json`](docs/identity.example.json)，获取方式见上游 README。

放到 `credentials/openhc-identity.json`，或设置环境变量 `OPENHC_IDENTITY_DIR` 指向所在目录。

> 身份文件含本机长期认证身份，**不要提交到仓库、不要分享给他人**。

### 3) FFmpeg

下载 Windows 版 FFmpeg（建议 gyan.dev 的 essentials build），解压后把 `ffmpeg.exe`、`ffplay.exe`
放到 `tools/ffmpeg/bin/`。

### 4) 编译 Java 桥

```powershell
powershell -ExecutionPolicy Bypass -File tools\Build-JavaBridge.ps1
```

### 5) zxing（二维码）

下载 [zxing core 3.5.3](https://repo1.maven.org/maven2/com/google/zxing/core/3.5.3/core-3.5.3.jar)，
放到 `tools/lib/core-3.5.3.jar`。

---

## 首次运行：准备依赖（重要）

仓库**不包含** jar / ffmpeg / 身份文件。把本仓库放到已有依赖的 OpenHC 项目目录旁后，运行：

```powershell
powershell -ExecutionPolicy Bypass -File tools\Setup.ps1
```

脚本会自动检查 JDK 17、协议栈 jar、FFmpeg、zxing、身份文件和 Java 桥，并在能找到上级项目依赖时自动复制（也可按下面「准备依赖」手动准备）。
之后双击 `OPENHC-PC.bat` 即可（启动器会先做依赖检查并给出提示）。

## 运行

双击 `OPENHC-PC.bat`（或 `powershell -STA -File tools\WirelessSim.ps1`）：

1. 点「启动监听」
2. 手机打开 HiCar，扫码（二维码与 6 位连接码显示在窗口里）
3. 连接成功后自动进入精简模式：画面 + 输入框 + 少量按键

快捷键：`F11` 全屏 / `Esc` 退出全屏 / `F1~F10` 选候选词 / 空格＝首候选 / 滚轮＝滑动。

### 自检

```powershell
powershell -ExecutionPolicy Bypass -File tools\WirelessSim.ps1 -Headless   # 蓝牙监听 + SDP + 配对就绪
powershell -ExecutionPolicy Bypass -STA -File tools\WirelessSim.ps1 -LayoutTest   # 界面/布局/键位
powershell -ExecutionPolicy Bypass -STA -File tools\WirelessSim.ps1 -RestartTest  # 断线自动重建
powershell -ExecutionPolicy Bypass -STA -File tools\WirelessSim.ps1 -SettingsTest # 设置持久化/日志轮转
powershell -ExecutionPolicy Bypass -STA -File tools\AudioTest.ps1          # 音频播放链路
powershell -ExecutionPolicy Bypass -STA -File tools\SdpTest.ps1            # SDP 报文解析
powershell -ExecutionPolicy Bypass -STA -File tools\BleTest.ps1            # BLE 广播载荷/GATT
```

## 配置

- `data/settings.json`：音量、静音、输入模式、精简模式、窗口大小、日志保留数、回连缓存等（自动生成）
- `data/trust-store.bin`：配对信任库（首次配对成功后生成；含私钥，勿分享）
- `logs/`：运行日志（自动轮转）

---

## 已知限制

- 投屏延迟约 0.3~0.5 秒
- 手机必须能加入电脑当前所在的 Wi-Fi（同网段模式；不支持热点模式）
- 中文只能通过"点击手机软键盘 → 手机输入法出候选 → 鼠标/F 键选词"输入，无法直接注入整句文本（手机端未协商 text 能力）
- 免扫码回连与 BLE 自动发现未稳定实现（见上）
- 数字键软键盘坐标按标准布局估算，可能需要用界面「校准」功能重新标定

---

## 作者与署名

- 派生项目作者 / 维护者：**yangjian**
- 上游项目 [OpenHC](https://github.com/gcbond/openhc) 作者：gcbond，版权归原作者所有
- 版权与许可声明见 [NOTICE](NOTICE) 与 [LICENSE](LICENSE)

## 许可与合规

- 本项目整体遵循 **GPL-3.0-only**，与上游 OpenHC 一致。见 [LICENSE](LICENSE)。
- 本项目**派生自** [OpenHC](https://github.com/gcbond/openhc)（作者 gcbond）；所用 0.3.2 协议栈来自社区维护分支 [LinkeZhang/OpenHC](https://github.com/LinkeZhang/OpenHC)。主要修改为：Windows 宿主、
  蓝牙 Win32 实现、视频解码与渲染、音频播放、中文输入、GUI 与自动化自检。上游源码/协议栈按其许可使用。
- 第三方组件见 [THIRD-PARTY.md](THIRD-PARTY.md)。
- 本仓库**不包含**任何华为私有组件（如 hosScrcpy、hdc）、不包含身份文件与配对数据。
- 如需分发二进制包（含 jar/ffmpeg），请同时提供对应源码与许可信息，遵守 GPL-3.0。

## 免责声明

本项目为个人研究/自用工具，与华为及其 HiCar 无任何隶属或授权关系；HiCar 是华为的商标。
请仅在自己拥有或获授权的设备与车辆上使用，遵守当地法律法规与厂商条款。使用者自行承担风险。

## 目录结构

```
OPENHC-PC.bat           启动器
selftest.bat            无界面自检
tools/
  WirelessSim.ps1       主程序（GUI + 会话编排 + 自检模式）
  WirelessBridge.java   协议桥（驱动上游 session/dmsdp/hisight，JVM 端）
  NativeBt.ps1          Win32 蓝牙 RFCOMM/SDP（内联 C#）
  VideoView.ps1         自绘视频面板（ffmpeg 解码原始帧渲染）
  AudioPlay.ps1         音频播放（ffplay）
  SoftKeyboard.ps1      软键盘坐标映射（中文输入）
  Sdp.ps1               SDP 客户端（查手机控制通道号）
  BleAdv.ps1            BLE 广播 + GATT（WinRT，csc 编译助手）
  Settings.ps1          设置持久化 / 日志轮转
  qr/QrGen.java         二维码生成
docs/                   设计文档、可行性评审、开发记录、身份示例
```

## 致谢

- [OpenHC](https://github.com/gcbond/openhc)：HiCar 车机端协议实现
- FFmpeg、zxing、Kotlin、BouncyCastle 等开源项目
