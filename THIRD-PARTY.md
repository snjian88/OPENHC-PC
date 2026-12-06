# 第三方组件与许可

OPENHC-PC 自身以 **GPL-3.0-only** 发布（见 [LICENSE](LICENSE)），并使用以下开源项目：

| 组件 | 版本 | 许可 | 用途 | 来源 |
|---|---|---|---|---|
| OpenHC（core:common / nearby / auth / session / dmsdp / hisight / tools:desktop） | 0.3.2 | GPL-3.0-only | HiCar 协议栈（Nearby、认证、DMSDP、HiSight 投屏） | https://github.com/LinkeZhang/OpenHC （上游原创：https://github.com/gcbond/openhc） |
| Kotlin stdlib | 2.1.20 | Apache-2.0 | 运行时 | https://kotlinlang.org |
| kotlinx-serialization-json / core | 1.8.1 | Apache-2.0 | JSON 编解码 | https://github.com/Kotlin/kotlinx.serialization |
| BouncyCastle bcprov-jdk18on | 1.79 | MIT | Ed25519 / X25519 | https://www.bouncycastle.org |
| zxing core | 3.5.3 | Apache-2.0 | 二维码生成 | https://github.com/zxing/zxing |
| FFmpeg（ffmpeg.exe / ffplay.exe） | 9.x | LGPL/GPL（取决于构建） | H.264 解码、PCM 播放 | https://ffmpeg.org |

## 分发注意

- 本仓库**不附带**上述二进制文件（jar / exe / dll），由使用者按 README 自行准备。
- 若分发打包版本（含 OpenHC 的 jar），必须同时提供**对应源码**并按 GPL-3.0 授权；修改过的文件需注明。
- FFmpeg 若随包分发，请提供其源码获取方式并遵守其许可（essentials build 通常含 GPL 组件）。
- 华为私有组件（hosScrcpy、hdc 等）不在本项目内，也不得再分发。
- `credentials/openhc-identity.json` 与 `data/trust-store.bin` 含本机长期认证身份/私钥，**不属于本仓库、不得分享**。

## 商标

HiCar 是华为技术有限公司的商标。本项目与华为无隶属或授权关系，仅为独立的互操作性研究/自用工具。
