# Board firmware

**English** · [Français](README.fr.md)

| Folder | Board | Build system | Output |
|---|---|---|---|
| [`vitaicontrol_s3/`](vitaicontrol_s3) | ESP32-S3 | Arduino (esp32 core **4.x**) | wired PS4 controller (TinyUSB) + Bluetooth LE Xbox / PS4 / PS5 |
| [`vitaicontrol_esp32/`](vitaicontrol_esp32) | classic ESP32 | ESP-IDF **6.1** | wireless PS4 controller (classic Bluetooth HID device, Device ID record) |
| [`prebuilt/`](prebuilt) | ESP32-S3 | — | `vitaicontrol_s3.bin`, merged image from 0x0 (fallback of `make_release.sh`) |

Both firmwares share: the AirVita Wi-Fi protocol, version 2 with signed packets (UDP 47820/47821, `avsec.c`), the `vicfg` settings sector at 0x290000, the same 4 MB partition table, the status line `AVPAD-STATUS` on the serial port (115200 bauds) and the BOOT button (3 s: forget the Vita, 10 s: forget the Bluetooth devices). See the [main README](../README.md#how-it-works) for the formats.

The easy way is the Mac installer. By hand:

## ESP32-S3 (Arduino)

```sh
arduino-cli compile \
  --fqbn "esp32:esp32:esp32s3:USBMode=default,CDCOnBoot=default,FlashSize=4M" \
  --build-property "upload.maximum_size=2621440" \
  --output-dir build firmware/vitaicontrol_s3
esptool --chip esp32s3 --port /dev/cu.usbserial-XXXX write_flash 0x0 build/vitaicontrol_s3.ino.merged.bin
```

- `USBMode=default` is **USB-OTG (TinyUSB)**, `CDCOnBoot=default` is **Disabled** (the host must only see the controller).
- `partitions.csv` of the sketch folder is used automatically; `upload.maximum_size` raises Arduino's size check to its 2.5 MB application.
- Arduino IDE: board **ESP32S3 Dev Module**, USB Mode **USB-OTG (TinyUSB)**, USB CDC On Boot **Disabled**, Flash Size **4MB**.
- Without a settings sector, the board starts the access point `VitaIControl-XXXX` (`config.h`).

## Classic ESP32 (ESP-IDF)

```sh
. $IDF_PATH/export.sh                      # ESP-IDF 6.1
idf.py -C firmware/vitaicontrol_esp32 build
idf.py -C firmware/vitaicontrol_esp32 -p /dev/cu.usbserial-XXXX flash monitor
```

`sdkconfig.defaults` turns on classic Bluetooth only, the HID device profile (`CONFIG_BT_HID_DEVICE_ENABLED`) and SDP (`CONFIG_BT_SDP_COMMON_ENABLED`, for the Sony Device ID record). Settings defaults: `main/config.h` (LED on GPIO 2).

## Writing only the settings

The installer writes a 4 KB sector at **0x290000** (layout in the [main README](../README.md#settings-sector-vicfg-0x290000-same-on-both-boards)); `esptool write_flash 0x290000 vicfg.bin` does the same by hand.
