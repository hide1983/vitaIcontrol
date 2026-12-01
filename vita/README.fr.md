# VitaIControl pour PS Vita

[English](README.md) · **Français**

Une application simple (title ID `VICT00001`) qui fait de la Vita une manette grâce à la carte VitaIControl : pas de recopie d'écran, pas de son, seulement la manette. Utilisation : voir le [README principal](../README.fr.md#lapplication-ps-vita).

## Fabrication

```sh
cd vita
bash build.sh          # VitaSDK ($VITASDK, /usr/local/vitasdk par défaut) ; installe libvita2d, libpng, zlib avec vdpm
```

Résultat : `build/VitaIControl.vpk`. L'assistant Mac l'embarque et l'installe sur la Vita à ta place (étape PS Vita) ; à la main : l'installer avec VitaShell (le copier par FTP avec le bouton SELECT, puis ✕ sur le fichier). Application « sûre » : pas de plugin noyau, pas d'autorisation « unsafe ».

## Sources

| Fichier | Rôle |
|---|---|
| `src/main.c` | réglages, commandes (touches, sticks, pavé arrière, boutons à l'écran), écran |
| `src/pad_wifi.c` | recherche de la carte et envoi (100 paquets par seconde), repris d'AirVita |
| `src/net.c` | démarrage du réseau, adresse IP, nom du Wi-Fi |
| `src/ui.c` | dessin (vita2d), repris d'AirVita |
| `src/log.c` | journal dans `ux0:data/VitaIControl/log.txt` |
| `src/touch_map.h` | zones tactiles, reprises de vita-ns-controller (MIT) |
| `sce_sys/` | icône et LiveArea |

Fichier de réglages : `ux0:data/VitaIControl/config.txt` (`token`, `pad_ip`, `swap_l`, `swap_r`, `lang`).
