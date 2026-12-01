# Third-party notices

## vita-ns-controller

`vita/src/touch_map.h` is copied from
[vita-ns-controller](https://github.com/kyokuheishin/vita-ns-controller)
(`protocol/touch_map.h`), under the MIT license:

MIT License

Copyright (c) 2026 kyokuheishin

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## AirVita

The Vita app (`vita/src/pad_wifi.c`, `ui.c`, `log.c`, `net.c`) and the
ESP32-S3 USB controller code come from [AirVita](https://github.com/hide1983/air-vita)
(GPL-3.0, same author).

## Build-time components (not in this repository)

- Arduino core for ESP32 and TinyUSB (Espressif, LGPL-2.1 / MIT), downloaded by `make_release.sh`.
- ESP-IDF (Espressif, Apache-2.0), downloaded by `make_release.sh`.
- esptool (Espressif, GPL-2.0-or-later), bundled in the built Mac app as a separate program.
- VitaSDK, libvita2d (MIT), libpng, zlib, used to build the Vita app.

The prebuilt ESP32-S3 image (`firmware/prebuilt/vitaicontrol_s3.bin`) is built
from `firmware/vitaicontrol_s3/` with the Arduino ESP32 core 4.0.0.
