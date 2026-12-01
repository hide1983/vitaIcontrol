#pragma once
/*
 * VitaIControl (ESP32-S3) - réglages par défaut.
 *
 * L'installeur « VitaIControl » écrit les vrais réglages (Wi-Fi, Bluetooth,
 * nom) dans un secteur à part de la mémoire flash (« vicfg », 0x290000, voir
 * partitions.csv) : ces valeurs ne servent que tant qu'il n'a rien écrit.
 */

/* Sans réglages de l'installeur, la carte crée son propre Wi-Fi :
 * « VitaIControl-XXXX » (XXXX = fin de l'adresse de la carte), mot de passe : */
#define DEFAULT_AP_PASSWORD "vitaicontrol"
#define DEFAULT_AP_CHANNEL  6

/* Nom affiché sur la Vita (et nom de la carte sur le réseau) */
#define DEFAULT_NAME "VitaIControl"

/* Bluetooth : l'ESP32-S3 ne connaît que le Bluetooth Low Energy ; il s'y
 * présente comme une manette Xbox sans fil (Series X|S). */
#define DEFAULT_BT_ENABLED 1
#define DEFAULT_BT_NAME    "Xbox Wireless Controller"

/* Ports réseau : identiques à ceux d'AirVita (la Vita n'a rien à changer) */
#define PAD_DATA_PORT      47820   /* touches envoyées par la Vita */
#define PAD_DISCOVERY_PORT 47821   /* recherche de l'adaptateur par la Vita */

/* Sans message de la Vita pendant ce temps, toutes les touches sont relâchées. */
#define PAD_FAILSAFE_MS 900

/* Bouton BOOT : maintenu 3 s = oublier la Vita associée,
 *               maintenu 10 s = oublier aussi les appareils Bluetooth */
#define PAD_RESET_PIN 0

/* Voyant RGB : GPIO 48 (DevKitC-1 v1.0), 38 (v1.1) ou 21 (ESP32-S3-Zero / Mini),
 * les trois sont essayés. Mettre -1 pour ne pas utiliser une de ces broches. */
/* #define PAD_LED_PIN  48 */
/* #define PAD_LED_PIN2 38 */
/* #define PAD_LED_PIN3 21 */
