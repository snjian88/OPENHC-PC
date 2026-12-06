# OPENHC-PC

> [中文文档](README.md)

> A Windows HiCar **car-head-unit simulator**: mirrors your phone's HiCar to your PC and lets you operate phone apps with a mouse and keyboard.

Built on the OpenHC 0.3.2 protocol stack (GPL-3.0-only). Version 0.3.2 came from the community-maintained fork [LinkeZhang/OpenHC](https://github.com/LinkeZhang/OpenHC); the original upstream project is [gcbond/openhc](https://github.com/gcbond/openhc). This repository provides the Windows host: a Bluetooth RFCOMM server/client, Wi-Fi networking, screen mirroring, audio playback, Chinese text input, and a PowerShell + C# GUI.

---

## Features

### Verified on real hardware

- HiCar phone pairing via QR code (Bluetooth control channel → authentication → Wi-Fi data channel → DMSDP → HiSight mirroring)
- Real-time mirroring (1280×720, H.264 decoded by ffmpeg into a custom-drawn window)
- **Mouse control**: click / drag / scroll, mapped to phone touch events
- **Keyboard input**: PC keyboard → tap the phone's on-screen keyboard (goes through the phone IME; supports Chinese pinyin with F1–F10 candidate selection)
- **Audio forwarding**: phone audio played on the PC (48 kHz / 2 ch / 16-bit PCM via ffplay), with mute support
- Compact / full mode auto-switching, fullscreen (F11), screenshot
- Automatic session rebuild after disconnect (QR code regenerated)
- Settings persistence (volume, input mode, window size, log retention)

### Experimental / incomplete

- **QR-less reconnect**: SDP channel query + scanning + cache implemented, but real-world success depends on the phone's HiCar state (not reliably verified)
- **BLE broadcast auto-discovery** (phone discovers the head unit): broadcast payload follows the upstream spec (FDEE Service Data + GATT), but no phone responded — **not working**
- Resolution adaptation: `VideoNegotiated(WxH)` switches panel and soft-keyboard coordinates; not verified on a real device with changing resolution
- AAC audio: not supported if the phone switches to AAC (currently PCM only)

---

## How it works

```
Phone HiCar ──Bluetooth RFCOMM──> Windows (this program)
  Control channel FE35: handshake (encrypted Nearby frames)
  Auth subchannel FE36: PAKE authentication → 16-byte session key
  Data channel negotiation: head unit declares Wi-Fi capability → sends connection string (same-subnet mode)
Phone joins the same Wi-Fi ──TCP──> head unit
  DMSDP device session + HiSight mirroring (H.264 / audio)
      │
      ├─ H.264 → ffmpeg decodes to raw frames → custom-drawn window (clickable / draggable)
      └─ PCM   → ffplay playback + saved to data/audio.pcm
```

- The protocol stack uses upstream OpenHC `core:*` jars (JVM), driven by `tools/WirelessBridge.java`
- Windows Bluetooth uses Win32 sockets (`AF_BTH` + RFCOMM/SDP) via inline C#
- GUI is PowerShell + WinForms; compiled C# types are cached in `tools/bin/*.dll` to speed up startup

---

## Requirements

- Windows 10/11 x64
- Bluetooth adapter with Classic Bluetooth (RFCOMM) support (Intel AX series tested)
- **JDK 17** (for the protocol bridge)
- **FFmpeg 9.x** (`ffmpeg.exe` and `ffplay.exe`)
- PowerShell 5.1 (built in)

## First-time setup: dependencies

This repository **does not include** binary jars, FFmpeg, or the identity file. Prepare them yourself:

### 1) Upstream protocol stack jars

Clone the community-maintained OpenHC fork (the 0.3.2 used by this project corresponds to tag `v-0.3.2-android6-v402`) and build the desktop tools:

```bash
git clone https://github.com/LinkeZhang/OpenHC.git
cd OpenHC
git checkout v-0.3.2-android6-v402
./gradlew :tools:desktop:installDist
```

Copy `tools/desktop/build/install/openhc-desktop/lib/*.jar` into this repository at:

```
build-jvm/tools/desktop/build/install/openhc-desktop/lib/
```

Or set the environment variable `OPENHC_LIB_DIR` to that lib directory.

### 2) Identity file

You need an `openhc-identity.json` (connection parameters: model ID, Nearby key material, auth service identity, etc. — **not distributed with the upstream source**).
See [`docs/identity.example.json`](docs/identity.example.json) for the format, and the upstream README for how to obtain it.

Place it at `credentials/openhc-identity.json`, or set `OPENHC_IDENTITY_DIR` to its directory.

> The identity file contains long-term local credentials. **Never commit it or share it.**

### 3) FFmpeg

Download a Windows FFmpeg build (gyan.dev essentials build recommended), extract it, and put `ffmpeg.exe` and `ffplay.exe` in `tools/ffmpeg/bin/`.

### 4) Compile the Java bridge

```powershell
powershell -ExecutionPolicy Bypass -File tools\Build-JavaBridge.ps1
```

### 5) zxing (QR code)

Download [zxing core 3.5.3](https://repo1.maven.org/maven2/com/google/zxing/core/3.5.3/core-3.5.3.jar) and place it at `tools/lib/core-3.5.3.jar`.

### 6) Automatic setup (optional)

Place this repository next to an existing OpenHC project directory that already has dependencies, then run:

```powershell
powershell -ExecutionPolicy Bypass -File tools\Setup.ps1
```

The script checks JDK 17, protocol jars, FFmpeg, zxing, the identity file, and the Java bridge, and copies dependencies from the parent project directory when available. After that, just double-click `OPENHC-PC.bat` (the launcher runs a dependency check first).

---

## Running

Double-click `OPENHC-PC.bat` (or `powershell -STA -File tools\WirelessSim.ps1`):

1. Click "Start"
2. Open HiCar on the phone and scan the QR code (QR code and 6-digit pairing code are shown in the window)
3. On success, the app switches to compact mode: video + input box + a few buttons

Shortcuts: `F11` fullscreen / `Esc` exit fullscreen / `F1`–`F10` select candidate word / `Space` = first candidate / scroll wheel = swipe.

### Self-tests

```powershell
powershell -ExecutionPolicy Bypass -File tools\WirelessSim.ps1 -Headless        # Bluetooth listen + SDP + pairing ready
powershell -ExecutionPolicy Bypass -STA -File tools\WirelessSim.ps1 -LayoutTest   # UI / layout / key bindings
powershell -ExecutionPolicy Bypass -STA -File tools\WirelessSim.ps1 -RestartTest  # automatic session rebuild
powershell -ExecutionPolicy Bypass -STA -File tools\WirelessSim.ps1 -SettingsTest # settings persistence / log rotation
powershell -ExecutionPolicy Bypass -STA -File tools\AudioTest.ps1            # audio playback chain
powershell -ExecutionPolicy Bypass -STA -File tools\SdpTest.ps1              # SDP packet parsing
powershell -ExecutionPolicy Bypass -STA -File tools\BleTest.ps1              # BLE payload / GATT
```

## Configuration

- `data/settings.json`: volume, mute, input mode, compact mode, window size, log retention, reconnect cache, etc. (generated automatically)
- `data/trust-store.bin`: pairing trust store (generated after first successful pairing; contains private keys — do not share)
- `logs/`: runtime logs (auto-rotated)

---

## Known limitations

- Mirroring latency is roughly 0.3–0.5 s
- The phone must be able to join the same Wi-Fi as the PC (same-subnet mode; hotspot mode is not supported)
- Chinese input works only by "tapping the phone's on-screen keyboard → phone IME candidates → mouse/F-key selection"; injecting whole sentences directly is not supported (the phone did not negotiate the text capability)
- QR-less reconnect and BLE auto-discovery are not reliably implemented (see above)
- Number-row soft-keyboard coordinates are estimated from a standard layout; you may need to recalibrate using the in-UI "Calibrate" function

---

## Author & attribution

- Derivative project author / maintainer: **yangjian**
- Upstream project [OpenHC](https://github.com/gcbond/openhc) by gcbond; copyright remains with the original author
- See [NOTICE](NOTICE) and [LICENSE](LICENSE) for copyright and license details

## License & compliance

- This project is licensed under **GPL-3.0-only**, consistent with upstream OpenHC. See [LICENSE](LICENSE).
- This project is **derived from** [OpenHC](https://github.com/gcbond/openhc) by gcbond; the 0.3.2 protocol stack came from the community fork [LinkeZhang/OpenHC](https://github.com/LinkeZhang/OpenHC). Main modifications: Windows host, Win32 Bluetooth implementation, video decoding and rendering, audio playback, Chinese input, GUI, and automated self-tests. Upstream source and protocol stack are used under their own license.
- Third-party components: see [THIRD-PARTY.md](THIRD-PARTY.md).
- This repository **contains no** Huawei proprietary components (such as hosScrcpy or hdc), no identity file, and no pairing data.
- If you distribute a binary package (containing jars / FFmpeg), you must also provide the corresponding source and license information in compliance with GPL-3.0.

## Disclaimer

This is a personal research / self-use tool. It is not affiliated with or endorsed by Huawei or HiCar. HiCar is a trademark of Huawei Technologies Co., Ltd. Use it only on devices and vehicles you own or are authorized to use, and comply with local laws and vendor terms. You use it at your own risk.

## Directory structure

```
OPENHC-PC.bat           Launcher
selftest.bat            Headless self-test
tools/
  WirelessSim.ps1       Main program (GUI + session orchestration + self-test modes)
  WirelessBridge.java   Protocol bridge (drives upstream session/dmsdp/hisight, JVM side)
  NativeBt.ps1          Win32 Bluetooth RFCOMM/SDP (inline C#)
  VideoView.ps1         Custom-drawn video panel (ffmpeg raw-frame rendering)
  AudioPlay.ps1         Audio playback (ffplay)
  SoftKeyboard.ps1      Soft-keyboard coordinate mapping (Chinese input)
  Sdp.ps1               SDP client (query the phone's control channel number)
  BleAdv.ps1            BLE advertising + GATT (WinRT, csc compilation helper)
  Settings.ps1          Settings persistence / log rotation
  qr/QrGen.java         QR code generation
docs/                   Design docs, feasibility review, development log, identity example
```

## Acknowledgements

- [OpenHC](https://github.com/gcbond/openhc): HiCar car-head-unit protocol implementation
- FFmpeg, zxing, Kotlin, BouncyCastle, and other open-source projects
