# VitaIControl pour Mac (assistant)

[English](README.md) · **Français**

Une application SwiftUI (macOS 13+, un seul fichier : [`VitaIControlInstaller.swift`](VitaIControlInstaller.swift)) qui fait toute l'installation : elle programme la carte avec l'`esptool` fourni (reconnaît la puce, écrit le bon programme et le secteur de réglages, lit le journal de la carte, la cherche sur le Wi-Fi), puis installe l'application PS Vita par le serveur FTP de VitaShell et la règle. En français et en anglais (sélecteur en bas à gauche).

## Fabrication

```sh
cd installer
bash make_release.sh
```

| Étape | Quoi |
|---|---|
| 1/5 | programme ESP32-S3 avec `arduino-cli` (téléchargé dans `.tools/` s'il manque) et le support ESP32 4.x d'Arduino |
| 2/5 | programme ESP32 classique avec ESP-IDF 6.1.1 (`$IDF_PATH`, ou téléchargé dans `.tools/`, ~2 Go ; Python 3.10+ requis) |
| 3/5 | l'application PS Vita avec `../vita/build.sh` (VitaSDK) |
| 4/5 | l'assistant, Apple Silicon + Intel |
| 5/5 | `dist/VitaIControl.app` (programmes dans `Contents/Resources/firmware/`, `esptool/`, `VitaIControl.vpk`) et `dist/VitaIControl-1.0.zip` |

Un programme qui ne compile pas est remplacé par celui de `../firmware/prebuilt/`, s'il existe. Options : `S3=OFF`, `ESP32=OFF`, `VITA=OFF`, `IDF_PATH=…`, `VITASDK=…`, `VIC_LANG=fr|en`.

## Ce à quoi il touche

- la carte, par son port série (esptool) : le programme (autour de la zone NVS, pour garder les appairages) et le secteur `vicfg` à 0x290000 ;
- la liste des Wi-Fi du Mac (autorisation de localisation, seulement pour afficher les noms des réseaux) et, si on clique sur « Mot de passe du Mac », le mot de passe Wi-Fi enregistré (macOS demande le mot de passe de session) ;
- la Vita, par le serveur FTP de VitaShell, seulement depuis l'étape « PS Vita » : il installe `VitaIControl.vpk` (commande `PROM` de VitaShell), écrit `ux0:data/VitaIControl/config.txt`, lit `ux0:data/AirVita/config.txt` (pour reprendre l'identité de la Vita) et ne le modifie que si « Régler aussi AirVita » est coché ;
- ses propres préférences (`com.vitaicontrol.installer`). Le mot de passe du Wi-Fi à rejoindre n'est pas gardé sur le Mac.

Aucun accès réseau en dehors du réseau local.
