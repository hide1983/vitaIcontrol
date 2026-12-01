# VitaIControl for Mac (installer)

**English** · [Français](README.fr.md)

A SwiftUI app (macOS 13+, a single file: [`VitaIControlInstaller.swift`](VitaIControlInstaller.swift)) that does the whole setup: it programs the board with the bundled `esptool` (detects the chip, writes the right firmware and the settings sector, reads the board's log, looks for the board on the Wi-Fi), then installs the PS Vita app through VitaShell's FTP server and sets it up. French and English (picker at the bottom left).

## Building

```sh
cd installer
bash make_release.sh
```

| Step | What |
|---|---|
| 1/5 | ESP32-S3 firmware with `arduino-cli` (downloaded into `.tools/` if missing) and the Arduino ESP32 core 4.x |
| 2/5 | classic ESP32 firmware with ESP-IDF 6.1.1 (`$IDF_PATH`, or downloaded into `.tools/`, ~2 GB; needs Python 3.10+) |
| 3/5 | the PS Vita app with `../vita/build.sh` (VitaSDK) |
| 4/5 | the installer, Apple Silicon + Intel |
| 5/5 | `dist/VitaIControl.app` (firmware in `Contents/Resources/firmware/`, `esptool/`, `VitaIControl.vpk`) and `dist/VitaIControl-1.0.zip` |

A firmware that does not build is replaced by the one in `../firmware/prebuilt/`, if any. Options: `S3=OFF`, `ESP32=OFF`, `VITA=OFF`, `IDF_PATH=…`, `VITASDK=…`, `VIC_LANG=fr|en`.

## What it touches

- the board, over its serial port (esptool): the firmware (around the NVS area, so the pairings stay) and the `vicfg` sector at 0x290000;
- the Mac's Wi-Fi list (location permission, only to show the network names) and, if you click "Mac's password", the saved Wi-Fi password (macOS asks for your login password);
- the Vita, through VitaShell's FTP server, only from the "PS Vita" step: it installs `VitaIControl.vpk` (VitaShell's `PROM` command), writes `ux0:data/VitaIControl/config.txt`, reads `ux0:data/AirVita/config.txt` (to reuse the Vita's identity) and changes it only if you tick "Also set AirVita";
- its own preferences (`com.vitaicontrol.installer`). The password of the Wi-Fi to join is not saved on the Mac.

No network access other than the local network.
