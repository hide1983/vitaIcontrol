# Programmes des cartes

[English](README.md) · **Français**

| Dossier | Carte | Outils | Résultat |
|---|---|---|---|
| [`vitaicontrol_s3/`](vitaicontrol_s3) | ESP32-S3 | Arduino (support esp32 **4.x**) | manette PS4 filaire (TinyUSB) + Bluetooth LE Xbox / PS4 / PS5 |
| [`vitaicontrol_esp32/`](vitaicontrol_esp32) | ESP32 classique | ESP-IDF **6.1** | manette PS4 sans fil (Bluetooth classique « HID device », enregistrement Device ID) |
| [`prebuilt/`](prebuilt) | ESP32-S3 | — | `vitaicontrol_s3.bin`, image complète depuis 0x0 (repli de `make_release.sh`) |

Points communs : le protocole Wi-Fi d'AirVita, version 2 aux paquets signés (UDP 47820/47821, `avsec.c`), le secteur de réglages `vicfg` à 0x290000, la même table de partitions de 4 Mo, la ligne d'état `AVPAD-STATUS` sur le port série (115200 bauds) et le bouton BOOT (3 s : oublier la Vita, 10 s : oublier les appareils Bluetooth). Formats : voir le [README principal](../README.fr.md#fonctionnement-technique).

Le plus simple est l'assistant Mac. À la main :

## ESP32-S3 (Arduino)

```sh
arduino-cli compile \
  --fqbn "esp32:esp32:esp32s3:USBMode=default,CDCOnBoot=default,FlashSize=4M" \
  --build-property "upload.maximum_size=2621440" \
  --output-dir build firmware/vitaicontrol_s3
esptool --chip esp32s3 --port /dev/cu.usbserial-XXXX write_flash 0x0 build/vitaicontrol_s3.ino.merged.bin
```

- `USBMode=default` = **USB-OTG (TinyUSB)**, `CDCOnBoot=default` = **Disabled** (l'appareil ne doit voir que la manette).
- Le `partitions.csv` du dossier est pris automatiquement ; `upload.maximum_size` relève le contrôle de taille d'Arduino à l'application de 2,5 Mo.
- Arduino IDE : carte **ESP32S3 Dev Module**, USB Mode **USB-OTG (TinyUSB)**, USB CDC On Boot **Disabled**, Flash Size **4MB**.
- Sans secteur de réglages, la carte crée le point d'accès `VitaIControl-XXXX` (`config.h`).

## ESP32 classique (ESP-IDF)

```sh
. $IDF_PATH/export.sh                      # ESP-IDF 6.1
idf.py -C firmware/vitaicontrol_esp32 build
idf.py -C firmware/vitaicontrol_esp32 -p /dev/cu.usbserial-XXXX flash monitor
```

`sdkconfig.defaults` n'active que le Bluetooth classique, le profil HID device (`CONFIG_BT_HID_DEVICE_ENABLED`) et le SDP (`CONFIG_BT_SDP_COMMON_ENABLED`, pour l'enregistrement Device ID de Sony). Valeurs par défaut : `main/config.h` (LED sur GPIO 2).

## Écrire seulement les réglages

L'assistant écrit un secteur de 4 Ko à **0x290000** (format dans le [README principal](../README.fr.md#secteur-de-réglages-vicfg-0x290000-commun-aux-deux-cartes)) ; `esptool write_flash 0x290000 vicfg.bin` fait la même chose à la main.
