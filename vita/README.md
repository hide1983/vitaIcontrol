# VitaIControl for PS Vita

**English** · [Français](README.fr.md)

A simple app (title ID `VICT00001`) that turns the Vita into a controller through the VitaIControl board: no screen mirroring, no sound, only the controller. Usage: see the [main README](../README.md#the-ps-vita-app).

## Building

```sh
cd vita
bash build.sh          # VitaSDK ($VITASDK, /usr/local/vitasdk by default); installs libvita2d, libpng, zlib with vdpm
```

Result: `build/VitaIControl.vpk`. The Mac installer bundles it and installs it on the Vita for you (PS Vita step); by hand: install it with VitaShell (copy it over FTP with the SELECT button, then ✕ on the file). A safe app: no kernel plugin, no "unsafe" permission.

## Source

| File | Role |
|---|---|
| `src/main.c` | settings, controls (buttons, sticks, rear touchpad, on-screen buttons), screen |
| `src/pad_wifi.c` | discovery of the board and sender thread (100 packets a second), from AirVita |
| `src/net.c` | network start, IP address, Wi-Fi name |
| `src/ui.c` | drawing kit (vita2d), from AirVita |
| `src/log.c` | log in `ux0:data/VitaIControl/log.txt` |
| `src/touch_map.h` | touch-zone constants, from vita-ns-controller (MIT) |
| `sce_sys/` | icon and LiveArea |

Settings file: `ux0:data/VitaIControl/config.txt` (`token`, `pad_ip`, `swap_l`, `swap_r`, `lang`).
