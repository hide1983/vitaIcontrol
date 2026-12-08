# VitaIControl

[English](README.md) · **Français**

[☕ Soutenir le projet](https://buymeacoffee.com/hide1983)

La **PS Vita devient une manette** pour **Mac, iPad et iPhone**, grâce à une petite carte **ESP32** à quelques euros. La Vita envoie ses touches à la carte par le **Wi-Fi** ; la carte se fait passer pour une vraie manette, **filaire (USB)** ou **sans fil (Bluetooth)**.

```
                                  ┌── USB ────────────► manette PS4 filaire           (ESP32-S3)
PS Vita ──Wi-Fi──► carte ESP32 ───┼── Bluetooth LE ───► manette Xbox (ou PS4/PS5*)    (ESP32-S3)
                                  └── Bluetooth ──────► manette PS4 sans fil          (ESP32 classique)
                                                                     * expérimental
```

**Pas de carte ?** Le Mac peut lui-même servir de manette pour ses jeux : une **manette PS4 virtuelle** (autorisation *Virtual HID* d'Apple, le programme `AirVita Pad.app` d'AirVita). Voir [Sans carte : la manette virtuelle du Mac](#sans-carte--la-manette-virtuelle-du-mac).

Le projet contient trois parties :

- **VitaIControl pour Mac et Windows** : un assistant qui fait tout : il programme la carte (programme + réglages Wi-Fi et Bluetooth) et installe l'application sur la Vita, sans Arduino, sans Terminal, sans client FTP.
- **Les programmes des cartes** : ESP32-S3 (filaire + Bluetooth LE) et ESP32 classique (Bluetooth classique).
- **VitaIControl pour PS Vita** : une application simple qui se connecte au Wi-Fi et fait de la Vita une manette.

Il reprend la partie manette d'[AirVita](https://github.com/hide1983/air-vita) (même protocole, version 2 aux paquets signés : AirVita 1.06+ en `pad=wifi` et son plugin Moonlight pilotent aussi ces cartes), sans la recopie d'écran.

## Sommaire

- [Matériel](#matériel)
- [Prérequis](#prérequis)
- [Installation rapide](#installation-rapide)
- [Wi-Fi : deux modes](#wi-fi--deux-modes)
- [Bluetooth](#bluetooth)
- [L'assistant Mac](#lassistant-mac)
- [Sans carte : la manette virtuelle du Mac](#sans-carte--la-manette-virtuelle-du-mac)
- [L'assistant Windows](#lassistant-windows)
- [L'application PS Vita](#lapplication-ps-vita)
- [Correspondance des touches](#correspondance-des-touches)
- [Voyants et bouton BOOT](#voyants-et-bouton-boot)
- [Dépannage](#dépannage)
- [Fabriquer soi-même](#fabriquer-soi-même)
- [Fonctionnement technique](#fonctionnement-technique)
- [État du projet](#état-du-projet)
- [Licences](#licences)

## Matériel

| Carte | Filaire (USB) | Sans fil (Bluetooth) |
|---|---|---|
| **ESP32-S3** (DevKitC-1, ESP32-S3-Zero, S3 Mini, XIAO ESP32S3…) | manette **PS4** (DualShock 4, Sony 054C:09CC) | manette **Xbox** Series (Bluetooth LE, 045E:0B13) ; en option **PS4** ou **PS5** (DualSense, 054C:0CE6), *expérimentales* |
| **ESP32 classique** (ESP32 DevKit, WROOM-32…) | — (pas d'USB natif) | manette **PS4** (DualShock 4, Bluetooth classique) |

**Pourquoi deux cartes ?** Une vraie manette PS4 ou PS5 sans fil utilise le **Bluetooth classique**, que seul l'ESP32 classique possède. L'ESP32-S3 n'a que le **Bluetooth Low Energy**, mais lui seul a l'**USB natif** nécessaire au mode filaire. Sur l'ESP32-S3, la manette Xbox (qui existe vraiment en Bluetooth LE) est le choix par défaut ; les modes PS4/PS5 en Bluetooth LE sont des essais : Apple pourrait ne pas les accepter.

Carte ESP32-S3 testée : **ESP32-S3 Mini** (une seule prise USB-C, LED RGB sur GPIO 21), [disponible ici](https://amzn.eu/d/0eFrbOGb). Prévoir un câble USB **de données** (pas seulement de charge).

## Prérequis

| Pour | Il faut |
|---|---|
| **Assistant** | un Mac sous **macOS 13 Ventura** ou plus récent (Apple Silicon ou Intel), ou un PC sous **Windows 10 (1903+) ou 11** |
| **Carte** | un ESP32-S3 ou un ESP32 classique, avec 4 Mo de mémoire flash (le cas de presque toutes les cartes) |
| **Wi-Fi** | un réseau **2,4 GHz** (la Vita et l'ESP32 ne connaissent pas le 5 GHz), ou le point d'accès de la carte |
| **PS Vita** | une Vita modifiée (HENkaku / Ensō ou h-encore) avec **VitaShell** pour installer le `.vpk` |
| **Appareil à piloter** | Mac, iPad ou iPhone (et tout appareil qui accepte une manette PS4 / Xbox) |

## Installation rapide

1. **Récupérer l'assistant** dans les [versions (Releases)](https://github.com/hide1983/vitaIcontrol/releases) : `VitaIControl-<version>.zip` pour Mac, `VitaIControl-Windows-<version>.zip` pour Windows (décompresser tout le dossier, puis lancer `VitaIControl.exe`). Ou le fabriquer (voir [Fabriquer soi-même](#fabriquer-soi-même)). Il contient les programmes des cartes et l'application Vita.
2. **Suivre ses étapes** : **Carte → Bluetooth → Wi-Fi → Programmer** (carte branchée au Mac ou au PC), puis **PS Vita** (ouvrir VitaShell et appuyer sur SELECT : l'assistant trouve la Vita, installe l'application et la règle pour ta carte), puis **Jouer** (ce qu'il reste à faire, pas à pas).

## Wi-Fi : deux modes

- **Point d'accès** : la carte crée son propre Wi-Fi (adresse `192.168.4.1`) et la Vita s'y connecte directement. Pas besoin de box, **latence la plus faible**. La Vita n'a alors plus Internet.
- **Rejoindre un Wi-Fi** : la carte se connecte à la box, comme la Vita. La Vita garde Internet (et la recopie AirPlay si elle utilise AirVita).

Sans réglages de l'assistant, la carte crée le point d'accès `VitaIControl-XXXX` (mot de passe `vitaicontrol`).

## Bluetooth

- **ESP32 classique** : manette **PS4 sans fil**. Dans **Réglages > Bluetooth** du Mac / iPad / iPhone, appairer « Wireless Controller ». Elle se reconnecte ensuite toute seule.
- **ESP32-S3** : choisir dans l'assistant **Xbox** (conseillé), **PS4** ou **PS5** (expérimentaux). Le Bluetooth ne démarre **que si aucun appareil ne voit la prise USB** dans les 4 s qui suivent la mise sous tension : une même carte n'est jamais deux manettes à la fois (sinon chaque appui compterait double). Pour le sans-fil, alimenter la carte avec un simple chargeur USB.
- Dès que le Bluetooth tourne, le Wi-Fi de la carte doit économiser l'énergie (la radio est partagée), ce qui peut retarder un peu les touches en mode « rejoindre un Wi-Fi ». Le mode **point d'accès** n'a pas ce défaut.

## L'assistant Mac

| Étape | Rôle |
|---|---|
| **Bienvenue** | avec une carte ESP32, ou **sans carte** (manette virtuelle du Mac : les étapes deviennent *Manette virtuelle*, *PS Vita*, *Jouer*) |
| **Carte** | choisir le port, **Détecter la carte** (esptool reconnaît ESP32-S3 / ESP32 classique) |
| **Bluetooth** | activer ou non ; type de manette (ESP32-S3) ; nom (vide = celui d'une vraie manette) ; oublier les appairages |
| **Wi-Fi** | rejoindre un réseau (liste des réseaux, mot de passe repris du trousseau du Mac) ou point d'accès (nom, mot de passe, canal) |
| **Programmer** | programme + réglages, ou **seulement les réglages** (garde le programme et les appairages) ; journal de la carte ; recherche de la carte sur le Wi-Fi |
| **PS Vita** | trouve la Vita (serveur FTP de VitaShell, bouton SELECT), **installe l'application VitaIControl** (commande d'installation de VitaShell) et écrit ses réglages (adresse de la carte, langue, identité de la Vita reprise d'AirVita) ; peut aussi régler AirVita en manette Wi-Fi |
| **Jouer** | les dernières étapes : Wi-Fi de la Vita (avec le mot de passe du point d'accès), brancher ou appairer la carte, lancer l'application |

Les appairages (Vita et appareils Bluetooth) **survivent à une reprogrammation** : l'assistant n'écrit pas dans la zone NVS (0x9000–0xE000), sauf si « oublier les appairages » est coché.

**Premier lancement** (application non signée par un développeur Apple) : macOS 15+ → Réglages Système > Confidentialité et sécurité > **Ouvrir quand même** ; macOS 13–14 → clic droit sur l'application > **Ouvrir**.

## Sans carte : la manette virtuelle du Mac

Comme dans AirVita 1.09, le Mac peut créer lui-même une **manette PS4 virtuelle**, alimentée par la Vita en Wi-Fi avec le même protocole signé que les cartes. Ses jeux voient une vraie manette ; aucun matériel, rien à programmer.

- **Le programme** : `AirVita Pad.app` d'[AirVita](https://github.com/hide1983/air-vita), signé par son auteur avec l'autorisation **Virtual HID** d'Apple (`com.apple.developer.hid.virtual.device`) : il marche avec la sécurité du Mac (SIP) activée. `make_release.sh` le reprend de la dernière version d'AirVita (impossible de le recompiler sans ce profil Developer ID) ; il est dans `VitaIControl.app/Contents/Helpers/`.
- **L'assistant** (choisir « Sans carte » sur la page Bienvenue) : l'étape *Manette virtuelle* le copie dans `~/Library/Application Support/VitaIControl/` et le lance avec la session du Mac (`~/Library/LaunchAgents/com.vitaicontrol.vpad.plist`, journal dans `~/Library/Logs/VitaIControl/virtual-controller.log`). Si l'agent AirVita le fait déjà tourner, VitaIControl se sert de celui-là.
- **Seulement les Vita autorisées** : l'étape *PS Vita* ajoute la clé de la Vita à la liste d'AirVita (`~/Library/Application Support/AirVita/tokens.txt`, partagée avec l'agent AirVita).
- **Sur la Vita** : l'application trouve le Mac toute seule, sous le nom « `<ton Mac>` (Mac) ». Si une carte répond aussi, l'application choisit la carte.
- **Limites** : seulement pour les jeux de ce Mac (un iPad, un iPhone ou Android demandent une carte) ; Mac seulement (pas de manette virtuelle sous Windows).

## L'assistant Windows

Les mêmes étapes et les mêmes réglages que l'assistant Mac, dans un `VitaIControl.exe` pour **Windows 10 (1903+) et 11** (.NET Framework 4.8, déjà inclus dans Windows : rien à installer). Décompresse **tout** le dossier `VitaIControl-Windows-<version>.zip` : `esptool\`, `firmware\` et `VitaIControl.vpk` doivent rester à côté du `.exe`.

- **Application non signée** : Windows peut afficher « Windows a protégé votre ordinateur » : **Informations complémentaires** > **Exécuter quand même**.
- **Port de la carte** : affiché par exemple `COM5 — USB-SERIAL CH340`. Les cartes à puce CH340 ou CP2102 peuvent demander leur pilote (souvent proposé par Windows Update). La prise USB native de l'ESP32-S3 n'en demande pas.
- **Liste des Wi-Fi** : Windows 11 ne montre les réseaux alentour que si la localisation est activée (Paramètres > Confidentialité et sécurité > Localisation, avec « Autoriser les applications de bureau à accéder à votre localisation ») ; sinon tape le nom. **Mot de passe enregistré** reprend celui que Windows garde pour ce Wi-Fi.
- **Chercher la carte sur le Wi-Fi** : si Windows demande si VitaIControl peut utiliser le réseau, accepte (réseau privé).
- **La Vita** : serveur FTP de VitaShell, par le `curl.exe` de Windows (Windows 10 1803 ou plus récent).

## L'application PS Vita

- Attend que la Vita soit sur le Wi-Fi (choisi dans **Paramètres > Réseau**), trouve la carte toute seule et envoie les touches 100 fois par seconde.
- Affiche l'état (Wi-Fi, carte trouvée, manette vue par le Mac / iPad / iPhone, **délai Wi-Fi max** mesuré par la carte) et une **vue en direct** des touches envoyées.
- Boutons à l'écran : **PS**, **clic du pavé tactile**, échange **L1/L2** et **R1/R2**, **Rechercher** la carte, **FR/EN**.
- **SELECT + START 2 s** : quitter. La Vita ne se met pas en veille tant que l'application est ouverte.
- Réglages : `ux0:data/VitaIControl/config.txt` — `pad_ip=` (adresse fixe de la carte, utile si la recherche échoue ; `192.168.4.1` en point d'accès), `swap_l`, `swap_r`, `lang`.
- L'identité de la Vita (`token`) est reprise d'AirVita s'il est installé : une carte déjà associée à AirVita accepte aussi l'application.

## Correspondance des touches

| Vita | Manette PS4 / PS5 | Manette Xbox |
|---|---|---|
| ✕ ○ □ △ | ✕ ○ □ △ | A B X Y |
| croix directionnelle, sticks | identiques | identiques |
| L / R | L1 / R1 | LB / RB |
| pavé arrière, haut gauche / droite | L2 / R2 | LT / RT |
| pavé arrière, bas gauche / droite | L3 / R3 | clic des sticks |
| SELECT / START | SHARE (Create) / OPTIONS | View / Menu |
| bouton **PS** à l'écran | PS | Xbox |
| bouton **Pavé tactile** à l'écran | clic du pavé tactile | Share |

Les options **L1/L2** et **R1/R2** échangent les gâchettes.

## Voyants et bouton BOOT

**ESP32-S3** (LED RGB) :

| Couleur | Signification |
|---|---|
| rouge clignotant lent | Wi-Fi introuvable (nom, réseau 5 GHz seulement, trop loin) |
| rouge clignotant rapide | mot de passe Wi-Fi refusé |
| rouge fixe | connexion au Wi-Fi en cours |
| orange | point d'accès actif, la Vita n'y est pas connectée |
| violet | aucun appareil ne voit la manette (ni USB, ni Bluetooth) |
| bleu | prête, en attente de la Vita |
| vert | la Vita envoie ses touches |

**ESP32 classique** (LED bleue, GPIO 2) : clignote vite = pas de Wi-Fi · lentement = pas d'appareil Bluetooth · éclair bref = connectée, en attente de la Vita · fixe = la Vita joue.

**Bouton BOOT** (carte alimentée) : **3 s** = oublier la Vita associée (la carte retient la première Vita qui lui parle) · **10 s** = oublier aussi les appareils Bluetooth, puis redémarrer.

## Dépannage

- **La carte ne répond pas à la programmation** : maintenir **BOOT**, appuyer sur **RESET** (ou rebrancher la carte en gardant BOOT), relâcher BOOT, recommencer. Fermer Arduino IDE ou tout moniteur série.
- **Aucun port n'apparaît** : essayer un autre câble (de données). Les cartes à puce CH340 / CP2102 demandent parfois un pilote sur les anciens macOS.
- **Rouge clignotant rapide alors que le mot de passe est bon**, avec une box Wi-Fi 7 (Freebox Ultra…) : désactiver le Wi-Fi 7 (802.11be) dans la box, ou utiliser le mode point d'accès.
- **« Carte associée à une autre Vita »** : maintenir BOOT 3 s sur la carte.
- **Une touche se répète** (un appui, plusieurs actions) : le plus souvent un retard du Wi-Fi — une touche relâchée en retard devient un appui long, que les jeux répètent. L'application VitaIControl affiche le **délai Wi-Fi max** mesuré par la carte (vert < 60 ms, orange < 150 ms, rouge au-delà). S'il est élevé : sur la Vita, désactiver **Paramètres > Paramètres d'économie d'énergie > Utiliser le Wi-Fi en mode d'économie d'énergie**, se rapprocher de la box, ou passer la carte en **point d'accès**. Vérifier aussi dans Réglages Système > Manettes de jeu qu'il n'y a qu'**une** manette (par ex. pas aussi la Vita en Bluetooth via le plugin d'AirVita).
- **Journal de la carte** : bouton « Journal de la carte » de l'assistant (prise série / UART). La ligne `AVPAD-STATUS` indique l'état ; `maxgap` (en ms) au-delà de quelques centaines signale un Wi-Fi chargé.
- **Journal de la Vita** : `ux0:data/VitaIControl/log.txt`.

## Fabriquer soi-même

```sh
# l'assistant Mac + les deux programmes de carte
cd installer && bash make_release.sh      # -> installer/dist/VitaIControl.app et VitaIControl-1.0.zip

# l'assistant Windows (PowerShell, SDK .NET), avec les programmes de firmware/prebuilt
powershell -ExecutionPolicy Bypass -File installer\windows\build.ps1   # -> installer/windows/dist/VitaIControl-Windows-1.0.zip

# l'application PS Vita
cd vita && bash build.sh                  # -> vita/build/VitaIControl.vpk
```

| Partie | Outils (installés au besoin par les scripts) |
|---|---|
| Assistant | outils de développement d'Apple (`xcode-select --install`) |
| Programme ESP32-S3 | `arduino-cli` + support ESP32 **4.x** d'Arduino (téléchargés dans `installer/.tools`) |
| Programme ESP32 classique | **ESP-IDF 6.1.1** (`$IDF_PATH`, sinon téléchargé dans `installer/.tools`, ~2 Go) et **Python 3.10+** (`brew install python@3.12`). Les bibliothèques d'Arduino n'incluent pas le Bluetooth classique « HID device ». |
| Application Vita | [VitaSDK](https://vitasdk.org) avec `libvita2d`, `libpng`, `zlib` (installés par `vdpm`), `cmake` |

`make_release.sh` fabrique tout, application Vita comprise (étape 3/5, avec `vita/build.sh`), et met le tout dans l'assistant. Si un programme de carte ne compile pas, `make_release.sh` prend celui de `firmware/prebuilt/` (le programme ESP32-S3 y est fourni). Sans VitaSDK, l'assistant est fabriqué sans l'application Vita (il peut quand même envoyer les réglages). Options : `S3=OFF`, `ESP32=OFF`, `VITA=OFF`, `IDF_PATH=…`, `VITASDK=…`, `VIC_LANG=fr|en`, `VIC_VERSION=…`, `STRICT=1` (tout depuis les sources, jamais de fichier précompilé), `DEPS_YES=1` (installe VitaSDK s'il manque).

### Fichiers des versions et leur vérification

Les fichiers des versions sont fabriqués par GitHub Actions depuis les sources de ce dépôt (`.github/workflows/release.yml`, `STRICT=1`) : les assistants `VitaIControl-<version>.zip` (Mac) et `VitaIControl-Windows-<version>.zip` (Windows, fabriqué sur une machine Windows avec les programmes et l'application Vita de la même exécution), `VitaIControl.vpk`, les deux programmes de carte (`vitaicontrol_s3.bin`, `vitaicontrol_esp32.bin`, à écrire en `0x0` avec esptool), les programmes non allégés (`VitaIControl-debug-symbols.zip`) et `SHA256SUMS.txt`. Chaque fichier a une attestation de provenance signée :

```sh
gh attestation verify VitaIControl-1.0.zip -R hide1983/vitaIcontrol   # fabriqué depuis ce dépôt ?
shasum -a 256 -c SHA256SUMS.txt                                       # fichier intact ?
```

Programmer une carte à la main (sans l'assistant) : voir [firmware/README.fr.md](firmware/README.fr.md).

## Fonctionnement technique

### Contenu du dépôt

| Dossier | Rôle |
|---|---|
| [`installer/`](installer/README.fr.md) | l'assistant Mac (SwiftUI) et `make_release.sh` ; `installer/windows/` : l'assistant Windows (C# WinForms) et `build.ps1` |
| [`firmware/`](firmware/README.fr.md) | programmes des cartes : `vitaicontrol_s3/` (Arduino), `vitaicontrol_esp32/` (ESP-IDF), `prebuilt/` |
| [`vita/`](vita/README.fr.md) | l'application PS Vita (VitaSDK) |

### Protocole Vita → carte (celui d'AirVita, version 2)

| Message | Sens | Contenu |
|---|---|---|
| recherche | Vita → diffusion UDP 47821 | `AVPAD? 2\n` |
| réponse | carte → Vita | `AVPAD! 2 <port> <associée 0/1> <nom>\n` |
| association | Vita → carte UDP 47820 | `AVKEY 2 <clé, 32 hexa>\n`, seulement à une carte qui répond associée=0 |
| touches | Vita → carte UDP 47820 | paquet de 40 octets `AVP2` (n° de séquence, identifiant de la Vita, session, touches SceCtrl, sticks, zones tactiles, drapeaux, signature HMAC-SHA256), 100 par seconde et à chaque changement |
| état | carte → Vita, 1 par seconde | `AVPAD+ 2 usb=<0/1> paired=<0/1> gap=<ms> in=<n> out=<n>\n` (usb = un appareil voit la manette ; gap = plus longue attente entre deux paquets sur les 5–10 dernières secondes ; in / out = appuis reçus de la Vita / envoyés à l'appareil, affichés par l'application Vita — toucher la carte d'état pour remettre à zéro) ou `AVPAD- 2 other-vita\n` |

La carte retient la clé de la première Vita (en mémoire flash) et n'accepte ensuite que les paquets signés avec elle ; les paquets rejoués sont écartés (session + n° de séquence). Elle relâche toutes les touches après 900 ms sans paquet. Le code de signature (`avsec.c`) est celui d'AirVita, le même dans les deux programmes et l'application Vita. L'application Vita pilote encore une carte pas encore mise à jour (protocole 1, sans signature) et demande de la mettre à jour.

### Secteur de réglages `vicfg` (0x290000, commun aux deux cartes)

Écrit par l'assistant ; 512 octets, petit-boutiste, le reste du secteur de 4 Ko à 0xFF :

| Offset | Taille | Contenu |
|---|---|---|
| 0 | 8 | `VICFG01\0` |
| 8 | 1 | mode Wi-Fi : 0 = rejoindre, 1 = point d'accès |
| 9 | 1 | canal du point d'accès (1–13) |
| 10 | 1 | Bluetooth : 0 / 1 |
| 11 | 1 | manette Bluetooth de l'ESP32-S3 : 0 = Xbox, 1 = PS4, 2 = PS5 |
| 12 | 33 | SSID à rejoindre |
| 45 | 65 | mot de passe à rejoindre |
| 110 | 33 | SSID du point d'accès |
| 143 | 65 | mot de passe du point d'accès (vide = ouvert) |
| 208 | 32 | nom affiché sur la Vita |
| 240 | 32 | nom Bluetooth |
| 508 | 4 | CRC-32 (zlib) des octets 0–507 |

### Table de partitions (4 Mo, les deux cartes)

`nvs` 0x9000 (appairages) · `otadata` 0xE000 · `app0` 0x10000 (2,5 Mo) · `vicfg` 0x290000 · `spiffs` 0x291000 · `coredump` 0x3F0000.

## État du projet

| Partie | État |
|---|---|
| ESP32-S3, manette PS4 filaire (USB) | **fonctionne** sur Mac, iPad et Android |
| ESP32-S3, Bluetooth LE Xbox | **fonctionne** (profil Xbox, testé par un utilisateur) ; oublier l'ancien jumelage sur l'appareil après la mise à jour du programme |
| ESP32-S3, Bluetooth LE PS4 / PS5 | compilé, **non testé** sur appareil ; probablement refusés par Apple |
| ESP32 classique, PS4 Bluetooth | compilé (ESP-IDF 6.1.1), **non testé** sur appareil |
| Assistant Mac | compilé et utilisé sur Mac (avec l'application Vita embarquée) |
| Manette virtuelle du Mac (sans carte) | reprend `AirVita Pad.app` d'AirVita (fonctionne dans AirVita 1.09) ; installée par l'assistant VitaIControl : **fonctionne** (testé par l'auteur) |
| Assistant Windows | compilé par GitHub Actions, son autotest passe (secteur de réglages identique à celui du Mac, toutes les pages dans les deux langues) ; **pas encore essayé** avec une carte et une Vita |
| Application PS Vita | **fonctionne** (installée par l'assistant) |

Les retours (issues) sont les bienvenus, surtout sur les modes Bluetooth.

## Soutenir le projet

VitaIControl est gratuit et open source. Pour soutenir son développement : [☕ buymeacoffee.com/hide1983](https://buymeacoffee.com/hide1983)

## Licences

- **VitaIControl** : GPL-3.0 (voir [`LICENSE`](LICENSE)). Une partie du code vient d'[AirVita](https://github.com/hide1983/air-vita) (GPL-3.0, même auteur).
- `vita/src/touch_map.h` vient de [vita-ns-controller](https://github.com/kyokuheishin/vita-ns-controller) (licence MIT) : voir [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

Projet indépendant, sans lien avec Sony, Microsoft ou Apple. PlayStation, PS Vita, DualShock et DualSense sont des marques de Sony Interactive Entertainment ; Xbox est une marque de Microsoft ; Mac, iPad, iPhone et macOS sont des marques d'Apple.
