# VitaIControl

**English** · [Français](README.fr.md)

[☕ Support the project](https://buymeacoffee.com/hide1983)

The **PS Vita becomes a game controller** for **Mac, iPad and iPhone**, through a small, cheap **ESP32** board. The Vita sends its buttons to the board over **Wi-Fi**; the board pretends to be a real controller, **wired (USB)** or **wireless (Bluetooth)**.

```
                                  ┌── USB ────────────► wired PS4 controller          (ESP32-S3)
PS Vita ──Wi-Fi──► ESP32 board ───┼── Bluetooth LE ───► Xbox controller (or PS4/PS5*) (ESP32-S3)
                                  └── Bluetooth ──────► wireless PS4 controller       (classic ESP32)
                                                                     * experimental
```

**No board?** The Mac itself can be the controller for its own games: a **virtual PS4 controller** (Apple's *Virtual HID* authorization, the `AirVita Pad.app` program of AirVita). See [Without a board: the Mac's virtual controller](#without-a-board-the-macs-virtual-controller).

The project has three parts:

- **VitaIControl for Mac and Windows**: an installer that does everything: programs the board (firmware + Wi-Fi and Bluetooth settings) and installs the Vita app, with no Arduino, no Terminal and no FTP client.
- **The board firmware**: ESP32-S3 (wired + Bluetooth LE) and classic ESP32 (classic Bluetooth).
- **VitaIControl for PS Vita**: a simple app that connects to the Wi-Fi and turns the Vita into a controller.

It reuses the controller part of [AirVita](https://github.com/hide1983/air-vita) (same protocol, version 2 with signed packets: AirVita 1.06+ with `pad=wifi` and its Moonlight plugin also drive these boards), without the screen mirroring.

## Contents

- [Hardware](#hardware)
- [Requirements](#requirements)
- [Quick start](#quick-start)
- [Wi-Fi: two modes](#wi-fi-two-modes)
- [Bluetooth](#bluetooth)
- [The Mac installer](#the-mac-installer)
- [Without a board: the Mac's virtual controller](#without-a-board-the-macs-virtual-controller)
- [The Windows installer](#the-windows-installer)
- [The PS Vita app](#the-ps-vita-app)
- [Button mapping](#button-mapping)
- [LEDs and BOOT button](#leds-and-boot-button)
- [Troubleshooting](#troubleshooting)
- [Building it yourself](#building-it-yourself)
- [How it works](#how-it-works)
- [Project status](#project-status)
- [Licenses](#licenses)

## Hardware

| Board | Wired (USB) | Wireless (Bluetooth) |
|---|---|---|
| **ESP32-S3** (DevKitC-1, ESP32-S3-Zero, S3 Mini, XIAO ESP32S3…) | **PS4** controller (DualShock 4, Sony 054C:09CC) | **Xbox** Series controller (Bluetooth LE, 045E:0B13); optionally **PS4** or **PS5** (DualSense, 054C:0CE6), *experimental* |
| **Classic ESP32** (ESP32 DevKit, WROOM-32…) | — (no native USB) | **PS4** controller (DualShock 4, classic Bluetooth) |

**Why two boards?** A real wireless PS4 or PS5 controller uses **classic Bluetooth**, which only the classic ESP32 has. The ESP32-S3 only has **Bluetooth Low Energy**, but it is the only one with the **native USB** needed for wired mode. On the ESP32-S3, the Xbox controller (which really exists over Bluetooth LE) is the default; the PS4/PS5 over Bluetooth LE modes are trials: Apple may not accept them.

Tested ESP32-S3 board: **ESP32-S3 Mini** (single USB-C port, RGB LED on GPIO 21), [available here](https://amzn.eu/d/0eFrbOGb). Use a USB **data** cable (not a charge-only one).

## Requirements

| For | You need |
|---|---|
| **Installer** | a Mac with **macOS 13 Ventura** or later (Apple Silicon or Intel), or a PC with **Windows 10 (1903+) or 11** |
| **Board** | an ESP32-S3 or a classic ESP32 with 4 MB of flash (almost every board) |
| **Wi-Fi** | a **2.4 GHz** network (the Vita and the ESP32 cannot use 5 GHz), or the board's access point |
| **PS Vita** | a modded Vita (HENkaku / Ensō or h-encore) with **VitaShell** to install the `.vpk` |
| **Device to control** | Mac, iPad or iPhone (and any device that accepts a PS4 / Xbox controller) |

## Quick start

1. **Get the installer** from the [Releases](https://github.com/hide1983/vitaIcontrol/releases): `VitaIControl-<version>.zip` for Mac, `VitaIControl-Windows-<version>.zip` for Windows (extract the whole folder, then run `VitaIControl.exe`). Or build it (see [Building it yourself](#building-it-yourself)). It contains the board firmware and the Vita app.
2. **Follow its steps**: **Board → Bluetooth → Wi-Fi → Program** (plug the board into the Mac or PC), then **PS Vita** (open VitaShell and press SELECT: the installer finds the Vita, installs the app and sets it up for your board), then **Play** (what is left to do, step by step).

## Wi-Fi: two modes

- **Access point**: the board creates its own Wi-Fi (address `192.168.4.1`) and the Vita connects to it directly. No router needed, **lowest latency**. The Vita then has no Internet.
- **Join a Wi-Fi**: the board connects to the router, like the Vita. The Vita keeps the Internet (and AirPlay mirroring if it uses AirVita).

Without settings from the installer, the board creates the access point `VitaIControl-XXXX` (password `vitaicontrol`).

## Bluetooth

- **Classic ESP32**: **wireless PS4 controller**. In the Mac / iPad / iPhone **Settings > Bluetooth**, pair "Wireless Controller". It then reconnects by itself.
- **ESP32-S3**: choose **Xbox** (advised), **PS4** or **PS5** (experimental) in the installer. Bluetooth **only starts when no device sees the USB port** within 4 s after power-up: one board is never two controllers at once (otherwise every press would count twice). For wireless use, power the board from a plain USB charger.
- As soon as Bluetooth runs, the board's Wi-Fi has to save power (the radio is shared), which can delay the buttons a little in "join a Wi-Fi" mode. The **access point** mode does not have this drawback.

## The Mac installer

| Step | What it does |
|---|---|
| **Welcome** | with an ESP32 board, or **without a board** (the Mac's virtual controller: the steps become *Virtual controller*, *PS Vita*, *Play*) |
| **Board** | choose the port, **Detect the board** (esptool recognizes ESP32-S3 / classic ESP32) |
| **Bluetooth** | on or off; controller type (ESP32-S3); name (empty = a real controller's one); forget the pairings |
| **Wi-Fi** | join a network (list of networks, password taken from the Mac's keychain) or access point (name, password, channel) |
| **Program** | firmware + settings, or **settings only** (keeps the firmware and the pairings); board log; look for the board on the Wi-Fi |
| **PS Vita** | finds the Vita (VitaShell's FTP server, SELECT button), **installs the VitaIControl app** (VitaShell's install command) and writes its settings (board address, language, the Vita's identity taken from AirVita); can also set AirVita to the Wi-Fi controller |
| **Play** | the last steps: the Vita's Wi-Fi (with the access point password), plugging in or pairing the board, starting the app |

Pairings (Vita and Bluetooth devices) **survive reprogramming**: the installer does not write to the NVS area (0x9000–0xE000), unless "forget the pairings" is ticked.

**First launch** (app not signed by an Apple developer): macOS 15+ → System Settings > Privacy & Security > **Open Anyway**; macOS 13–14 → right-click the app > **Open**.

## Without a board: the Mac's virtual controller

As in AirVita 1.09, the Mac can create a **virtual PS4 controller** itself, fed by the Vita over Wi-Fi with the same signed protocol as the boards. Its games see a real controller; no hardware, nothing to program.

- **The program**: `AirVita Pad.app` from [AirVita](https://github.com/hide1983/air-vita), signed by its author with Apple's **Virtual HID** authorization (`com.apple.developer.hid.virtual.device`): it works with the Mac's security (SIP) on. `make_release.sh` takes it from AirVita's latest release (it cannot be rebuilt without that Developer ID profile); it is in `VitaIControl.app/Contents/Helpers/`.
- **The installer** (choose "Without a board" on the Welcome page): the *Virtual controller* step copies it to `~/Library/Application Support/VitaIControl/` and starts it with the Mac session (`~/Library/LaunchAgents/com.vitaicontrol.vpad.plist`, log in `~/Library/Logs/VitaIControl/virtual-controller.log`). If AirVita's agent already runs it, VitaIControl uses that one.
- **Approved Vitas only**: the *PS Vita* step adds the Vita's key to AirVita's list (`~/Library/Application Support/AirVita/tokens.txt`, shared with AirVita's agent).
- **On the Vita**: the app finds the Mac by itself, as "`<your Mac>` (Mac)". If a board answers too, the app picks the board.
- **Limits**: only for the games of that Mac (an iPad, an iPhone or Android need a board); Mac only (no virtual controller on Windows).

## The Windows installer

The same steps and the same settings as the Mac installer, in a `VitaIControl.exe` for **Windows 10 (1903+) and 11** (.NET Framework 4.8, already part of Windows: nothing to install). Extract the **whole** `VitaIControl-Windows-<version>.zip` folder: `esptool\`, `firmware\` and `VitaIControl.vpk` must stay next to the `.exe`.

- **Unsigned app**: Windows may show "Windows protected your PC": **More info** > **Run anyway**.
- **Board port**: shown as `COM5 — USB-SERIAL CH340`, for example. Boards with a CH340 or CP2102 chip may need their driver (often offered by Windows Update). The ESP32-S3's native USB port needs no driver.
- **Wi-Fi list**: Windows 11 shows the nearby networks only when location is on (Settings > Privacy & security > Location, with "Let desktop apps access your location"); otherwise type the name. **Saved password** takes the one Windows keeps for that Wi-Fi.
- **Look for the board on the Wi-Fi**: if Windows asks whether VitaIControl may use the network, allow it (private network).
- **The Vita**: VitaShell's FTP server, through Windows' `curl.exe` (Windows 10 1803 or later).

## The PS Vita app

- Waits for the Vita's Wi-Fi (chosen in **Settings > Network**), finds the board by itself and sends the buttons 100 times a second.
- Shows the status (Wi-Fi, board found, controller seen by the Mac / iPad / iPhone, **max Wi-Fi delay** measured by the board) and a **live view** of the buttons sent.
- On-screen buttons: **PS**, **touchpad click**, **L1/L2** and **R1/R2** swaps, **Search** for the board again, **FR/EN**.
- **SELECT + START for 2 s**: quit. The Vita does not go to sleep while the app is open.
- Settings: `ux0:data/VitaIControl/config.txt` — `pad_ip=` (fixed address of the board, useful if the search fails; `192.168.4.1` for its access point), `swap_l`, `swap_r`, `lang`.
- The Vita's identity (`token`) is taken from AirVita when it is installed: a board already paired with AirVita accepts the app too.

## Button mapping

| Vita | PS4 / PS5 controller | Xbox controller |
|---|---|---|
| ✕ ○ □ △ | ✕ ○ □ △ | A B X Y |
| D-pad, sticks | same | same |
| L / R | L1 / R1 | LB / RB |
| rear touchpad, top left / right | L2 / R2 | LT / RT |
| rear touchpad, bottom left / right | L3 / R3 | stick clicks |
| SELECT / START | SHARE (Create) / OPTIONS | View / Menu |
| on-screen **PS** button | PS | Xbox |
| on-screen **Touchpad** button | touchpad click | Share |

The **L1/L2** and **R1/R2** options swap the triggers.

## LEDs and BOOT button

**ESP32-S3** (RGB LED):

| Color | Meaning |
|---|---|
| slow red blink | Wi-Fi not found (name, 5 GHz-only network, too far) |
| fast red blink | Wi-Fi password refused |
| steady red | connecting to the Wi-Fi |
| orange | access point on, the Vita is not connected to it |
| purple | no device sees the controller (neither USB nor Bluetooth) |
| blue | ready, waiting for the Vita |
| green | the Vita sends its buttons |

**Classic ESP32** (blue LED, GPIO 2): fast blink = no Wi-Fi · slow = no Bluetooth device · short flash = connected, waiting for the Vita · steady = the Vita is playing.

**BOOT button** (board powered): **3 s** = forget the paired Vita (the board remembers the first Vita that talks to it) · **10 s** = also forget the Bluetooth devices, then restart.

## Troubleshooting

- **The board does not answer when programming**: hold **BOOT**, press **RESET** (or plug the board in again while holding BOOT), release BOOT, try again. Close Arduino IDE or any serial monitor.
- **No port shows up**: try another (data) cable. Boards with a CH340 / CP2102 chip may need a driver on older macOS.
- **Fast red blink although the password is right**, with a Wi-Fi 7 router (Freebox Ultra…): turn Wi-Fi 7 (802.11be) off in the router, or use the access point mode.
- **"Board paired with another Vita"**: hold BOOT for 3 s on the board.
- **A button repeats** (one press, several actions): usually Wi-Fi delay — a button released late becomes a long press, which games repeat. The VitaIControl app shows the **max Wi-Fi delay** measured by the board (green < 60 ms, orange < 150 ms, red above). If it is high: on the Vita, turn off **Settings > Power Save Settings > Use Wi-Fi in Power Save Mode**, move closer to the router, or use the board's **access point** mode. Also check in System Settings > Game Controllers that there is only **one** controller (e.g. not also the Vita over Bluetooth through AirVita's plugin).
- **Board log**: "Board log" button of the installer (serial / UART port). The `AVPAD-STATUS` line gives the state; a `maxgap` (ms) above a few hundred means a busy Wi-Fi.
- **Vita log**: `ux0:data/VitaIControl/log.txt`.

## Building it yourself

```sh
# the Mac installer + both board firmwares
cd installer && bash make_release.sh      # -> installer/dist/VitaIControl.app and VitaIControl-1.0.zip

# the Windows installer (PowerShell, .NET SDK), with the programs of firmware/prebuilt
powershell -ExecutionPolicy Bypass -File installer\windows\build.ps1   # -> installer/windows/dist/VitaIControl-Windows-1.0.zip

# the PS Vita app
cd vita && bash build.sh                  # -> vita/build/VitaIControl.vpk
```

| Part | Tools (installed by the scripts when missing) |
|---|---|
| Installer | Apple developer tools (`xcode-select --install`) |
| ESP32-S3 firmware | `arduino-cli` + Arduino ESP32 core **4.x** (downloaded into `installer/.tools`) |
| Classic ESP32 firmware | **ESP-IDF 6.1.1** (`$IDF_PATH`, otherwise downloaded into `installer/.tools`, ~2 GB) and **Python 3.10+** (`brew install python@3.12`). Arduino's libraries do not include the classic Bluetooth "HID device" profile. |
| Vita app | [VitaSDK](https://vitasdk.org) with `libvita2d`, `libpng`, `zlib` (installed by `vdpm`), `cmake` |

`make_release.sh` builds everything, the Vita app included (step 3/5, with `vita/build.sh`), and puts it all in the installer. If a board firmware does not build, `make_release.sh` takes the one in `firmware/prebuilt/` (the ESP32-S3 firmware is provided there). Without VitaSDK, the installer is built without the Vita app (it can still send the settings). Options: `S3=OFF`, `ESP32=OFF`, `VITA=OFF`, `IDF_PATH=…`, `VITASDK=…`, `VIC_LANG=fr|en`, `VIC_VERSION=…`, `STRICT=1` (everything from source, never a prebuilt file), `DEPS_YES=1` (installs VitaSDK when missing).

### Release files and their verification

Release files are built by GitHub Actions from this repository's source (`.github/workflows/release.yml`, `STRICT=1`): the installers `VitaIControl-<version>.zip` (Mac) and `VitaIControl-Windows-<version>.zip` (Windows, built on a Windows machine with the programs and the Vita app of the same run), `VitaIControl.vpk`, the two board programs (`vitaicontrol_s3.bin`, `vitaicontrol_esp32.bin`, to write at `0x0` with esptool), the unstripped programs (`VitaIControl-debug-symbols.zip`) and `SHA256SUMS.txt`. Each file has a signed build provenance attestation:

```sh
gh attestation verify VitaIControl-1.0.zip -R hide1983/vitaIcontrol   # built from this repository?
shasum -a 256 -c SHA256SUMS.txt                                       # file unchanged?
```

Programming a board by hand (without the installer): see [firmware/README.md](firmware/README.md).

## How it works

### Repository content

| Folder | Role |
|---|---|
| [`installer/`](installer/README.md) | the Mac installer (SwiftUI) and `make_release.sh`; `installer/windows/`: the Windows installer (C# WinForms) and `build.ps1` |
| [`firmware/`](firmware/README.md) | board firmware: `vitaicontrol_s3/` (Arduino), `vitaicontrol_esp32/` (ESP-IDF), `prebuilt/` |
| [`vita/`](vita/README.md) | the PS Vita app (VitaSDK) |

### Vita → board protocol (AirVita's, version 2)

| Message | Direction | Content |
|---|---|---|
| discovery | Vita → UDP broadcast 47821 | `AVPAD? 2\n` |
| answer | board → Vita | `AVPAD! 2 <port> <paired 0/1> <name>\n` |
| pairing | Vita → board UDP 47820 | `AVKEY 2 <key, 32 hex>\n`, only to a board that says paired=0 |
| buttons | Vita → board UDP 47820 | 40-byte `AVP2` packet (sequence number, Vita id, session, SceCtrl buttons, sticks, touch zones, flags, HMAC-SHA256 signature), 100 per second and on every change |
| status | board → Vita, once a second | `AVPAD+ 2 usb=<0/1> paired=<0/1> gap=<ms> in=<n> out=<n>\n` (usb = a device sees the controller; gap = longest wait between two packets over the last 5–10 s; in / out = presses received from the Vita / sent to the host, shown by the Vita app — touch the status card to reset) or `AVPAD- 2 other-vita\n` |

The board remembers the first Vita's key (in flash) and then only accepts packets signed with it; replayed packets are dropped (session + sequence number). It releases every button after 900 ms without a packet. The signing code (`avsec.c`) is AirVita's, the same in the two firmwares and the Vita app. The Vita app still drives a board not updated yet (protocol 1, unsigned) and asks to update it.

### Settings sector `vicfg` (0x290000, same on both boards)

Written by the installer; 512 bytes, little endian, the rest of the 4 KB sector is 0xFF:

| Offset | Size | Content |
|---|---|---|
| 0 | 8 | `VICFG01\0` |
| 8 | 1 | Wi-Fi mode: 0 = join, 1 = access point |
| 9 | 1 | access point channel (1–13) |
| 10 | 1 | Bluetooth: 0 / 1 |
| 11 | 1 | ESP32-S3 Bluetooth controller: 0 = Xbox, 1 = PS4, 2 = PS5 |
| 12 | 33 | SSID to join |
| 45 | 65 | password to join |
| 110 | 33 | access point SSID |
| 143 | 65 | access point password (empty = open) |
| 208 | 32 | name shown on the Vita |
| 240 | 32 | Bluetooth name |
| 508 | 4 | CRC-32 (zlib) of bytes 0–507 |

### Partition table (4 MB, both boards)

`nvs` 0x9000 (pairings) · `otadata` 0xE000 · `app0` 0x10000 (2.5 MB) · `vicfg` 0x290000 · `spiffs` 0x291000 · `coredump` 0x3F0000.

## Project status

| Part | Status |
|---|---|
| ESP32-S3, wired PS4 controller (USB) | **works** on Mac, iPad and Android |
| ESP32-S3, Bluetooth LE Xbox | **works** (Xbox profile, reported by a user); forget the old pairing on the host after updating the firmware |
| ESP32-S3, Bluetooth LE PS4 / PS5 | builds, **not tested** on a device; probably refused by Apple |
| Classic ESP32, PS4 over Bluetooth | builds (ESP-IDF 6.1.1), **not tested** on a device |
| Mac installer | builds and runs on a Mac (with the Vita app bundled) |
| Mac virtual controller (no board) | uses AirVita's `AirVita Pad.app` (works in AirVita 1.09); installed by VitaIControl's installer: **works** (tested by the author) |
| Windows installer | builds on GitHub Actions, its self-test passes (settings sector identical to the Mac one, every page in both languages); **not yet tried** with a board and a Vita |
| PS Vita app | **works** (installed by the installer) |

Feedback (issues) is welcome, especially on the Bluetooth modes.

## Support the project

VitaIControl is free and open source. To support its development: [☕ buymeacoffee.com/hide1983](https://buymeacoffee.com/hide1983)

## Licenses

- **VitaIControl**: GPL-3.0 (see [`LICENSE`](LICENSE)). Part of the code comes from [AirVita](https://github.com/hide1983/air-vita) (GPL-3.0, same author).
- `vita/src/touch_map.h` comes from [vita-ns-controller](https://github.com/kyokuheishin/vita-ns-controller) (MIT license): see [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

Independent project, not affiliated with Sony, Microsoft or Apple. PlayStation, PS Vita, DualShock and DualSense are trademarks of Sony Interactive Entertainment; Xbox is a trademark of Microsoft; Mac, iPad, iPhone and macOS are trademarks of Apple.
