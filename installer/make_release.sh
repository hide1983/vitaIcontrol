#!/bin/bash
# Compile les deux programmes de la carte et l'assistant, et fabrique
# « VitaIControl.app » + un .zip à partager.
#
#   cd ~/VitaIControl/installer && bash make_release.sh
#
#   1/5  ESP32-S3  (manette PS4 filaire + Bluetooth LE) : arduino-cli
#        (téléchargé dans installer/.tools s'il manque, + support ESP32 4.x)
#   2/5  ESP32 classique (manette PS4 Bluetooth) : ESP-IDF 6.1.1
#        ($IDF_PATH s'il existe, sinon téléchargé dans installer/.tools, ~2 Go)
#   3/5  application PS Vita (VitaSDK, vita/build.sh) : l'assistant l'installe
#        sur la Vita par le FTP de VitaShell
#   4/5  assistant (Intel + Apple Silicon)
#   5/5  application + .zip
#
# Si un programme ne compile pas, celui de firmware/prebuilt/ est pris à la
# place (s'il existe).
#
# Options (variables d'environnement) :
#   S3=ON|OFF       compiler le programme ESP32-S3                 [ON]
#   ESP32=ON|OFF    compiler le programme ESP32 classique          [ON]
#   VITA=ON|OFF     compiler l'application PS Vita                 [ON]
#   VITASDK=...     VitaSDK                                        [/usr/local/vitasdk]
#   IDF_PATH=...    ESP-IDF déjà installé (6.1 conseillé)
#   VIC_LANG=fr|en  langue des messages                            [macOS]
#   VIC_VERSION=... numéro de version de l'application             [1.0]
#   DEPS_YES=1      installer VitaSDK tout seul s'il manque (CI)   [0]
#   VPAD=OFF        sans la manette virtuelle du Mac (AirVita Pad.app) [ON]
#   VPAD_APP=...    chemin d'un AirVita Pad.app à utiliser          [dernière version d'AirVita]
#   STRICT=1        tout compiler depuis les sources : jamais de
#                   programme précompilé, erreur si une partie
#                   manque (CI : les fichiers publiés et attestés)  [0]
set -euo pipefail

if [ -z "${VIC_LANG:-}" ]; then
    VIC_LANG=$(defaults read -g AppleLanguages 2>/dev/null | sed -n '2s/[^a-z]*\([a-z][a-z]\).*/\1/p' || true)
fi
[ "${VIC_LANG:-}" = fr ] || VIC_LANG=en
t() { if [ "$VIC_LANG" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
FW="$ROOT/firmware"
TOOLS="$HERE/.tools"
OUT="$HERE/dist"
APP="$OUT/VitaIControl.app"
WORK="$OUT/work"
VERSION="${VIC_VERSION:-1.0}"
IDF_VERSION="v6.1.1"
ARDUINO_URL="https://espressif.github.io/arduino-esp32/package_esp32_index.json"

step() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
warn() { printf '\033[33m%s\033[0m\n' "$*"; }
fail() { printf '\n\033[31m%s%s\033[0m\n' "$(t 'Erreur : ' 'Error: ')" "$*"; exit 1; }
strict() { [ "${STRICT:-0}" = 1 ]; }

/usr/bin/xcrun --find swiftc >/dev/null 2>&1 || {
    xcode-select --install >/dev/null 2>&1 || true
    fail "$(t "outils de développement d'Apple absents : installe-les (fenêtre de macOS) puis relance." "Apple's developer tools are missing: install them (macOS window) then run again.")"
}

rm -rf "$WORK"
mkdir -p "$WORK" "$TOOLS"

S3_BIN=""
ESP32_BIN=""
ESPTOOL_DIR=""

# ---------------------------------------------------------------- arduino-cli
arduino_cli() {
    local cli
    cli="$(command -v arduino-cli || true)"
    if [ -z "$cli" ]; then
        cli="$TOOLS/arduino-cli"
        if [ ! -x "$cli" ]; then
            local arch=macOS_64bit
            [ "$(uname -m)" = arm64 ] && arch=macOS_ARM64
            t "Téléchargement d'arduino-cli ($arch)..." "Downloading arduino-cli ($arch)..." >&2; echo >&2
            curl -fsSL "https://downloads.arduino.cc/arduino-cli/arduino-cli_latest_${arch}.tar.gz" \
                | tar xz -C "$TOOLS" arduino-cli \
            || curl -fsSL "https://downloads.arduino.cc/arduino-cli/arduino-cli_latest_macOS_64bit.tar.gz" \
                | tar xz -C "$TOOLS" arduino-cli \
            || return 1
        fi
    fi
    echo "$cli"
}

# ----------------------------------------------------------- 1/4 ESP32-S3
step "1/5 $(t "Programme ESP32-S3 (PS4 filaire + Xbox Bluetooth LE)" "ESP32-S3 firmware (wired PS4 + Xbox Bluetooth LE)")"
build_s3() {
    local cli
    cli="$(arduino_cli)" || return 1
    "$cli" core update-index --additional-urls "$ARDUINO_URL" || return 1
    # the firmware uses the Bluetooth API of the 4.x cores
    local installed
    installed="$("$cli" core list --additional-urls "$ARDUINO_URL" | awk '$1 == "esp32:esp32" { print $2 }')"
    case "$installed" in
        4.*) ;;
        *)
            t "Installation du support ESP32 d'Arduino 4.x (une seule fois, quelques minutes)..." "Installing Arduino ESP32 4.x support (only once, a few minutes)..."; echo
            "$cli" core install esp32:esp32 --additional-urls "$ARDUINO_URL" || return 1 ;;
    esac
    # one 2.5 MB application in partitions.csv (USB + Wi-Fi + Bluetooth LE)
    "$cli" compile --fqbn "esp32:esp32:esp32s3:USBMode=default,CDCOnBoot=default,FlashSize=4M" \
        --build-property "upload.maximum_size=2621440" \
        --additional-urls "$ARDUINO_URL" --output-dir "$WORK/s3" "$FW/vitaicontrol_s3" || return 1
    [ -f "$WORK/s3/vitaicontrol_s3.ino.merged.bin" ] || return 1
    S3_BIN="$WORK/s3/vitaicontrol_s3.ino.merged.bin"

    # esptool from the ESP32 package, shipped in the app to program the boards
    local data tool
    data="$("$cli" config get directories.data 2>/dev/null || echo "$HOME/Library/Arduino15")"
    tool="$(find "$data/packages/esp32/tools/esptool_py" -maxdepth 3 -type f -name esptool 2>/dev/null | sort | tail -1)"
    [ -n "$tool" ] && ESPTOOL_DIR="$(dirname "$tool")"
    return 0
}
if [ "${S3:-ON}" = ON ]; then
    build_s3 || { S3_BIN=""; warn "$(t "(programme ESP32-S3 non compilé)" "(ESP32-S3 firmware not built)")"; }
fi
strict && [ -z "$S3_BIN" ] && fail "$(t "programme ESP32-S3 non compilé (STRICT=1)" "ESP32-S3 firmware not built (STRICT=1)")"
if [ -z "$S3_BIN" ] && [ -f "$FW/prebuilt/vitaicontrol_s3.bin" ]; then
    S3_BIN="$FW/prebuilt/vitaicontrol_s3.bin"
    t "-> programme précompilé : $S3_BIN" "-> prebuilt firmware: $S3_BIN"; echo
fi

# ---------------------------------------------------- 2/4 classic ESP32
step "2/5 $(t "Programme ESP32 classique (PS4 Bluetooth, ESP-IDF $IDF_VERSION)" "Classic ESP32 firmware (PS4 Bluetooth, ESP-IDF $IDF_VERSION)")"
build_esp32() {
    if [ -z "${IDF_PATH:-}" ] || [ ! -f "${IDF_PATH:-}/export.sh" ]; then
        export IDF_PATH="$TOOLS/esp-idf"
        if [ ! -f "$IDF_PATH/export.sh" ]; then
            command -v git >/dev/null || return 1
            t "Téléchargement d'ESP-IDF $IDF_VERSION (une seule fois, ~2 Go)..." "Downloading ESP-IDF $IDF_VERSION (only once, ~2 GB)..."; echo
            rm -rf "$IDF_PATH"
            git clone --depth 1 --branch "$IDF_VERSION" --recursive --shallow-submodules -j 8 \
                https://github.com/espressif/esp-idf.git "$IDF_PATH" || return 1
        fi
        if ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' 2>/dev/null; then
            warn "$(t "ESP-IDF 6 demande Python 3.10 ou plus récent : brew install python@3.12 (https://brew.sh), puis relance." "ESP-IDF 6 needs Python 3.10 or newer: brew install python@3.12 (https://brew.sh), then run again.")"
            return 1
        fi
        if [ ! -f "$TOOLS/.idf-installed-$IDF_VERSION" ]; then
            t "Installation des outils d'ESP-IDF pour l'ESP32 (une seule fois)..." "Installing the ESP-IDF tools for the ESP32 (only once)..."; echo
            "$IDF_PATH/install.sh" esp32 || return 1
            touch "$TOOLS/.idf-installed-$IDF_VERSION"
        fi
    fi
    # shellcheck disable=SC1091
    . "$IDF_PATH/export.sh" >/dev/null || return 1
    local build="$WORK/esp32"
    idf.py -C "$FW/vitaicontrol_esp32" -B "$build" -D SDKCONFIG="$build/sdkconfig" build || return 1
    # one image from 0x0 (bootloader at 0x1000, partition table, program)
    if ! idf.py -C "$FW/vitaicontrol_esp32" -B "$build" -D SDKCONFIG="$build/sdkconfig" merge-bin -o merged.bin >/dev/null 2>&1; then
        (cd "$build" && python -m esptool --chip esp32 merge_bin -o merged.bin @flash_args) || return 1
    fi
    [ -f "$build/merged.bin" ] || return 1
    ESP32_BIN="$build/merged.bin"
}
if [ "${ESP32:-ON}" = ON ]; then
    # in a subshell: export.sh changes PATH and the Python environment
    if ( build_esp32 && cp "$WORK/esp32/merged.bin" "$WORK/vitaicontrol_esp32.bin" ); then
        ESP32_BIN="$WORK/vitaicontrol_esp32.bin"
    else
        warn "$(t "(programme ESP32 classique non compilé)" "(classic ESP32 firmware not built)")"
    fi
fi
strict && [ -z "$ESP32_BIN" ] && fail "$(t "programme ESP32 classique non compilé (STRICT=1)" "classic ESP32 firmware not built (STRICT=1)")"
if [ -z "$ESP32_BIN" ] && [ -f "$FW/prebuilt/vitaicontrol_esp32.bin" ]; then
    ESP32_BIN="$FW/prebuilt/vitaicontrol_esp32.bin"
    t "-> programme précompilé : $ESP32_BIN" "-> prebuilt firmware: $ESP32_BIN"; echo
fi

# ----------------------------------------------------------- 3/5 Vita app
step "3/5 $(t "Application PS Vita (VitaSDK)" "PS Vita app (VitaSDK)")"
VITA_VPK=""
# VitaSDK missing: installed with vdpm only when asked (DEPS_YES=1, for the CI)
install_vitasdk() {
    local sdk="${VITASDK:-/usr/local/vitasdk}"
    [ -x "$sdk/bin/arm-vita-eabi-gcc" ] && return 0
    [ "${DEPS_YES:-0}" = 1 ] || return 0
    t "Installation de VitaSDK dans $sdk (vdpm)..." "Installing VitaSDK in $sdk (vdpm)..."; echo
    rm -rf "$TOOLS/vdpm"
    git clone --depth 1 https://github.com/vitasdk/vdpm "$TOOLS/vdpm" || return 1
    (cd "$TOOLS/vdpm" && ./bootstrap-vitasdk.sh --install-dir "$sdk") || return 1
    [ -x "$sdk/bin/arm-vita-eabi-gcc" ]
}
if [ "${VITA:-ON}" = ON ]; then
    install_vitasdk || warn "$(t "(installation de VitaSDK impossible)" "(VitaSDK could not be installed)")"
    # in a subshell: build.sh changes PATH
    if ( bash "$ROOT/vita/build.sh" ) && [ -f "$ROOT/vita/build/VitaIControl.vpk" ]; then
        VITA_VPK="$ROOT/vita/build/VitaIControl.vpk"
    else
        warn "$(t "(application Vita non compilée : VitaSDK manquant ? L'assistant pourra quand même envoyer les réglages à la Vita)" "(Vita app not built: VitaSDK missing? The installer can still send the settings to the Vita)")"
    fi
fi
strict && [ -z "$VITA_VPK" ] && fail "$(t "application Vita non compilée (STRICT=1)" "Vita app not built (STRICT=1)")"
if [ -z "$VITA_VPK" ] && [ -f "$ROOT/vita/prebuilt/VitaIControl.vpk" ]; then
    VITA_VPK="$ROOT/vita/prebuilt/VitaIControl.vpk"
    t "-> application précompilée : $VITA_VPK" "-> prebuilt app: $VITA_VPK"; echo
fi

[ -n "$S3_BIN$ESP32_BIN" ] || fail "$(t "aucun programme pour la carte : l'assistant ne servirait à rien." "no board firmware at all: the installer would be useless.")"

# esptool: the Arduino one, otherwise the standalone release
if [ -z "$ESPTOOL_DIR" ]; then
    data="$HOME/Library/Arduino15"
    tool="$(find "$data/packages/esp32/tools/esptool_py" -maxdepth 3 -type f -name esptool 2>/dev/null | sort | tail -1 || true)"
    [ -n "$tool" ] && ESPTOOL_DIR="$(dirname "$tool")"
fi
if [ -z "$ESPTOOL_DIR" ]; then
    v="v5.3.1"
    arch=macos-amd64
    [ "$(uname -m)" = arm64 ] && arch=macos-arm64
    t "Téléchargement d'esptool $v..." "Downloading esptool $v..."; echo
    mkdir -p "$TOOLS/esptool"
    curl -fsSL "https://github.com/espressif/esptool/releases/download/$v/esptool-$v-$arch.tar.gz" \
        | tar xz -C "$TOOLS/esptool" --strip-components 1 \
        || fail "$(t "esptool introuvable" "esptool not found")"
    ESPTOOL_DIR="$TOOLS/esptool"
fi

# ---------------------------------------------------------- 3/4 installer
step "4/5 $(t "Assistant" "Installer") (Intel + Apple Silicon)"
SWIFT_SRC="$HERE/VitaIControlInstaller.swift"
/usr/bin/xcrun swiftc -O -parse-as-library -target arm64-apple-macos13.0 "$SWIFT_SRC" -o "$WORK/installer-arm64"
if /usr/bin/xcrun swiftc -O -parse-as-library -target x86_64-apple-macos13.0 "$SWIFT_SRC" -o "$WORK/installer-x86_64" 2>/dev/null; then
    /usr/bin/lipo -create "$WORK/installer-arm64" "$WORK/installer-x86_64" -output "$WORK/installer"
else
    t "(version Intel non compilée : l'assistant ne marchera que sur les Mac Apple Silicon)" "(Intel version not built: the installer will only run on Apple Silicon Macs)"; echo
    cp "$WORK/installer-arm64" "$WORK/installer"
fi

# --------------------------------------------------------- 4/4 application
step "5/5 Application"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/firmware" "$APP/Contents/Resources/esptool"
cp "$WORK/installer" "$APP/Contents/MacOS/VitaIControl"
[ -n "$S3_BIN" ] && cp "$S3_BIN" "$APP/Contents/Resources/firmware/vitaicontrol_s3.bin"
[ -n "$ESP32_BIN" ] && cp "$ESP32_BIN" "$APP/Contents/Resources/firmware/vitaicontrol_esp32.bin"
cp -R "$ESPTOOL_DIR/." "$APP/Contents/Resources/esptool/"
[ -n "$VITA_VPK" ] && cp "$VITA_VPK" "$APP/Contents/Resources/VitaIControl.vpk"

# the Mac's virtual controller (no board): the version-pinned AirVita Mac installer.
# It embeds the helper signed with Apple's Virtual HID authorization
# (Developer ID profile for com.airvita.vpad); it cannot be built here.
# VPAD_APP=<path of an AirVita Pad.app> to use another copy, VPAD=OFF to skip.
VPAD_SRC="${VPAD_APP:-}"
if [ -z "$VPAD_SRC" ] && [ "${VPAD:-ON}" = ON ]; then
    # Keep the release, asset and SHA-256 together when updating the helper.
    VPAD_URL="https://github.com/hide1983/air-vita/releases/download/v1.09/Installer-AirVita-01.09.zip"
    VPAD_SHA256="125f0f0bfb8d6290491ab124b19cd82c521c208e0286ec464e0f8c24006c1db6"
    VPAD_ZIP="$WORK/airvita-installer.zip"
    t "Récupération de AirVita Pad.app (AirVita v1.09)..." "Getting AirVita Pad.app (AirVita v1.09)..."; echo
    if curl -fsSL --retry 3 --connect-timeout 15 --max-time 180 "$VPAD_URL" -o "$VPAD_ZIP"; then
        if [ "$(shasum -a 256 "$VPAD_ZIP" | awk '{print $1}')" = "$VPAD_SHA256" ]; then
            rm -rf "$WORK/airvita-installer" && mkdir -p "$WORK/airvita-installer"
            if ditto -x -k "$VPAD_ZIP" "$WORK/airvita-installer"; then
                VPAD_SRC=$(find "$WORK/airvita-installer" -maxdepth 4 -type d -name "AirVita Pad.app" | head -1)
            else
                warn "$(t "Archive AirVita impossible à extraire" "Could not extract AirVita archive")"
            fi
        else
            warn "$(t "Somme SHA-256 de l'archive AirVita incorrecte" "AirVita archive SHA-256 mismatch")"
        fi
    else
        warn "$(t "Téléchargement de l'archive AirVita impossible" "Could not download AirVita archive")"
    fi
fi
if [ -n "$VPAD_SRC" ] && codesign --verify --strict "$VPAD_SRC" 2>/dev/null; then
    mkdir -p "$APP/Contents/Helpers"
    ditto "$VPAD_SRC" "$APP/Contents/Helpers/AirVita Pad.app"
    t "   AirVita Pad.app ($(codesign -dv "$VPAD_SRC" 2>&1 | grep -o 'TeamIdentifier=.*'))" "   AirVita Pad.app ($(codesign -dv "$VPAD_SRC" 2>&1 | grep -o 'TeamIdentifier=.*'))"; echo
elif [ "${VPAD:-ON}" = ON ]; then
    strict && fail "$(t "AirVita Pad.app introuvable ou mal signé (STRICT=1)" "AirVita Pad.app not found or badly signed (STRICT=1)")"
    warn "$(t "(sans manette virtuelle : AirVita Pad.app introuvable)" "(without the virtual controller: AirVita Pad.app not found)")"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>         <string>VitaIControl</string>
    <key>CFBundleIdentifier</key>         <string>com.vitaicontrol.installer</string>
    <key>CFBundleName</key>               <string>VitaIControl</string>
    <key>CFBundleDisplayName</key>        <string>VitaIControl</string>
    <key>CFBundlePackageType</key>        <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>$VERSION</string>
    <key>CFBundleVersion</key>            <string>$(date +%Y%m%d%H%M)</string>
    <key>LSMinimumSystemVersion</key>     <string>13.0</string>
    <key>NSHighResolutionCapable</key>    <true/>
    <key>LSApplicationCategoryType</key>  <string>public.app-category.utilities</string>
    <key>CFBundleDevelopmentRegion</key>  <string>fr</string>
    <key>CFBundleAllowMixedLocalizations</key> <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Pour trouver la carte VitaIControl et la PS Vita sur le réseau.</string>
    <key>NSLocationWhenInUseUsageDescription</key>
    <string>macOS ne donne les noms des réseaux Wi-Fi qu'aux applications autorisées à la localisation : l'assistant s'en sert seulement pour proposer ton Wi-Fi à la carte.</string>
    <key>NSLocationUsageDescription</key>
    <string>macOS ne donne les noms des réseaux Wi-Fi qu'aux applications autorisées à la localisation : l'assistant s'en sert seulement pour proposer ton Wi-Fi à la carte.</string>
</dict>
</plist>
PLIST
mkdir -p "$APP/Contents/Resources/fr.lproj" "$APP/Contents/Resources/en.lproj"
cat > "$APP/Contents/Resources/fr.lproj/InfoPlist.strings" <<'STRINGS'
"NSLocalNetworkUsageDescription" = "Pour trouver la carte VitaIControl et la PS Vita sur le réseau.";
"NSLocationWhenInUseUsageDescription" = "macOS ne donne les noms des réseaux Wi-Fi qu'aux applications autorisées à la localisation : l'assistant s'en sert seulement pour proposer ton Wi-Fi à la carte.";
"NSLocationUsageDescription" = "macOS ne donne les noms des réseaux Wi-Fi qu'aux applications autorisées à la localisation : l'assistant s'en sert seulement pour proposer ton Wi-Fi à la carte.";
STRINGS
cat > "$APP/Contents/Resources/en.lproj/InfoPlist.strings" <<'STRINGS'
"NSLocalNetworkUsageDescription" = "To find the VitaIControl board and the PS Vita on the network.";
"NSLocationWhenInUseUsageDescription" = "macOS only gives Wi-Fi network names to apps allowed to use location: the installer only uses it to offer your Wi-Fi to the board.";
"NSLocationUsageDescription" = "macOS only gives Wi-Fi network names to apps allowed to use location: the installer only uses it to offer your Wi-Fi to the board.";
STRINGS

# every program inside esptool's folder, so that macOS lets it run
find "$APP/Contents/Resources/esptool" -type f -perm -u+x -exec codesign --force -s - {} \; 2>/dev/null || true
# not --deep: AirVita Pad.app keeps its own Developer ID signature (Apple's authorization)
codesign --force -s - "$APP"

ZIP="$OUT/VitaIControl-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

# unstripped programs of this build, to read a crash dump of the board
# (esp-coredump / addr2line) or of the Vita (vita-parse-core)
rm -rf "$OUT/debug"
mkdir -p "$OUT/debug"
[ -f "$WORK/s3/vitaicontrol_s3.ino.elf" ] && cp "$WORK/s3/vitaicontrol_s3.ino.elf" "$OUT/debug/vitaicontrol_s3.elf"
[ -f "$WORK/esp32/vitaicontrol_esp32.elf" ] && cp "$WORK/esp32/vitaicontrol_esp32.elf" "$OUT/debug/"
[ -n "$VITA_VPK" ] && [ -f "$ROOT/vita/build/vitaicontrol" ] && cp "$ROOT/vita/build/vitaicontrol" "$OUT/debug/vitaicontrol_vita.elf"
rm -rf "$WORK"

step "$(t "Terminé" "Done")"
echo "Application : $APP"
echo "$(t "À partager  :" "To share    :") $ZIP"
[ -n "$S3_BIN" ] || warn "$(t "(sans programme ESP32-S3)" "(without the ESP32-S3 firmware)")"
[ -n "$ESP32_BIN" ] || warn "$(t "(sans programme ESP32 classique)" "(without the classic ESP32 firmware)")"
[ -n "$VITA_VPK" ] || warn "$(t "(sans application PS Vita)" "(without the PS Vita app)")"
