#!/bin/bash
# Compile l'application PS Vita VitaIControl -> vita/build/VitaIControl.vpk
#
#   cd ~/VitaIControl/vita && bash build.sh
#
# Demande VitaSDK (le même que pour AirVita, $VITASDK, /usr/local/vitasdk par
# défaut) ; installe libvita2d, libpng et zlib avec vdpm s'ils manquent.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
export VITASDK="${VITASDK:-/usr/local/vitasdk}"
export PATH="$VITASDK/bin:$PATH"

[ -f "$VITASDK/share/vita.cmake" ] || {
    echo "VitaSDK introuvable dans $VITASDK : installe-le (https://vitasdk.org) ou indique VITASDK=..."
    exit 1
}
command -v cmake >/dev/null || { echo "cmake manque : brew install cmake"; exit 1; }

for pkg in libvita2d libpng zlib; do
    case "$pkg" in
        libvita2d) lib=libvita2d.a ;;
        libpng) lib=libpng.a ;;
        zlib) lib=libz.a ;;
    esac
    if [ ! -f "$VITASDK/arm-vita-eabi/lib/$lib" ]; then
        echo "Installation de $pkg (vdpm)..."
        vdpm "$pkg"
    fi
done

cmake -S "$HERE" -B "$HERE/build" -DCMAKE_MAKE_PROGRAM=/usr/bin/make
cmake --build "$HERE/build"
echo
echo "Application : $HERE/build/VitaIControl.vpk"
echo "Sur la Vita : copie le .vpk avec VitaShell (FTP : bouton SELECT), puis ✕ sur le fichier pour l'installer."
