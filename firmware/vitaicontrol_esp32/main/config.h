#pragma once
/*
 * VitaIControl (ESP32 classique) - réglages par défaut.
 *
 * L'installeur « VitaIControl » écrit les vrais réglages (Wi-Fi, Bluetooth,
 * nom) dans un secteur à part de la mémoire flash (« vicfg », 0x290000, voir
 * partitions.csv) : ces valeurs ne servent que tant qu'il n'a rien écrit.
 */

#define FIRMWARE_VERSION "1.0"

/* Sans réglages de l'installeur, la carte crée son propre Wi-Fi :
 * « VitaIControl-XXXX » (XXXX = fin de l'adresse de la carte), mot de passe : */
#define DEFAULT_AP_PASSWORD "vitaicontrol"
#define DEFAULT_AP_CHANNEL  6

/* Nom affiché sur la Vita (et nom de la carte sur le réseau) */
#define DEFAULT_NAME "VitaIControl"

/* Bluetooth « classique » : la carte se présente comme une manette PS4
 * sans fil (DualShock 4, Sony 054C:09CC) */
#define DEFAULT_BT_ENABLED 1
#define DEFAULT_BT_NAME    "Wireless Controller"

/* Ports réseau : identiques à ceux d'AirVita (la Vita n'a rien à changer) */
#define PAD_DATA_PORT      47820
#define PAD_DISCOVERY_PORT 47821

/* Sans message de la Vita pendant ce temps, toutes les touches sont relâchées. */
#define PAD_FAILSAFE_MS 900

/* Bouton BOOT : maintenu 3 s = oublier la Vita associée,
 *               maintenu 10 s = oublier aussi les appareils Bluetooth */
#define PAD_RESET_GPIO 0

/* Voyant : GPIO 2 sur la plupart des cartes « ESP32 DevKit » (LED bleue).
 * -1 pour ne pas l'utiliser. */
#define LED_GPIO 2
#define LED_ON_LEVEL 1
