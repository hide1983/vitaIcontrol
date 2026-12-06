/*
 * VitaIControl - ESP32-S3 firmware
 *
 * Turns a PS Vita into a game controller for a Mac, an iPad or an iPhone.
 * The Vita (AirVita "pad=wifi", or the airvita_remote_pad plugin) sends its
 * buttons over Wi-Fi; the board passes them on:
 *
 *   - wired (native USB port): a wired DualShock 4 (Sony 054C:09CC), the
 *     same code as the AirVita Pad adapter;
 *   - wireless (Bluetooth LE): an Xbox Wireless Controller (Series X|S,
 *     Microsoft 045E:0B13). The ESP32-S3 has no "classic" Bluetooth, so it
 *     cannot be a wireless PS4 controller: that is the job of the classic
 *     ESP32 firmware (firmware/vitaicontrol_esp32).
 *
 *   Vita --Wi-Fi (UDP 47820)--> ESP32-S3 --USB--> "Wireless Controller" (PS4)
 *                                        --BLE--> "Xbox Wireless Controller"
 *
 * Wi-Fi: either the board joins an existing network (the Vita's), or it
 * creates its own access point and the Vita connects to it.
 *
 * The settings (Wi-Fi, Bluetooth, names) are written by the VitaIControl
 * installer in the "vicfg" sector (partitions.csv, 0x290000); without them
 * the board creates the access point "VitaIControl-XXXX" (config.h).
 *
 * Arduino IDE / arduino-cli, "esp32" boards by Espressif (4.x), board
 * "ESP32S3 Dev Module", Flash Size 4MB:
 *   USB Mode        : USB-OTG (TinyUSB)
 *   USB CDC On Boot : Disabled
 *
 * Network protocol: AirVita's version 2, signed packets (avsec.h, little endian):
 *   discovery, Vita -> broadcast:47821  "AVPAD? 2\n"
 *             board -> Vita             "AVPAD! 2 <data port> <paired 0|1> <name>\n"
 *   pairing,   Vita -> board:47820      "AVKEY 2 <key, 32 hex>\n" (only while not paired)
 *   input,     Vita -> board:47820      avsec_pad_packet_t ("AVP2", 40 bytes, HMAC)
 *   status,    board -> Vita (1 per s)  "AVPAD+ 2 usb=<0|1> paired=<0|1> gap=<ms> in=<n> out=<n>\n"
 *              (usb: a host sees the controller, over USB or Bluetooth)
 *              (in / out: presses received from the Vita / sent to the host)
 *              (gap: longest wait between two packets of the Vita over the
 *              last 5 to 10 s; the VitaIControl app shows it)
 *                                    or "AVPAD- 2 other-vita\n"
 * The first Vita key received is remembered (in flash, where the version 1
 * firmware kept the Vita's token: a board already paired stays paired); every
 * packet must then carry that Vita's id and signature. AirVita (pad=wifi) and
 * its Moonlight plugin talk to the board the same way.
 *   BOOT held 3 s : forget the Vita
 *   BOOT held 10 s: forget the Vita and the Bluetooth devices, restart
 *
 * Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.
 */
#include <Arduino.h>
#include <WiFi.h>
#include <WiFiUdp.h>
#include <Preferences.h>
#include <esp_partition.h>
#include <esp_flash.h>
#include <esp_wifi.h>
#include "USB.h"
#include "USBHID.h"
#include <BLE.h>

#include "config.h"
#include "vic_controls.h"   /* struct Controls */
#include "avsec.h"          /* AirVita's signed packets (protocol 2) */

#if ARDUINO_USB_MODE
#error "Outils > USB Mode : choisir « USB-OTG (TinyUSB) »"
#endif
#if ARDUINO_USB_CDC_ON_BOOT
#warning "Outils > USB CDC On Boot : choisir « Disabled » pour que l'hôte ne voie que la manette"
#endif

#define FIRMWARE_VERSION "1.1"

/* ------------------------------------------------------------------ */
/* settings: "vicfg" sector written by the installer                   */
/* ------------------------------------------------------------------ */
/*
 * 512 bytes, little endian (same layout for the ESP32-S3 and the ESP32):
 *     0  magic     "VICFG01\0"
 *     8  wifi_mode 0 = join a network, 1 = access point
 *     9  ap_channel 1..13
 *    10  bt_enabled 0 / 1
 *    11  bt_profile 0 = Xbox controller, 1 = PS4, 2 = PS5 controller (experimental)
 *    12  sta_ssid[33]   45  sta_pass[65]
 *   110  ap_ssid[33]   143  ap_pass[65]
 *   208  name[32]      240  bt_name[32]
 *   272  reserved (0)
 *   508  CRC-32 (zlib) of bytes 0..507
 */
#define VICFG_SUBTYPE 0x99
#define VICFG_OFFSET  0x290000
#define VICFG_SIZE    512

enum { VIC_WIFI_JOIN = 0, VIC_WIFI_AP = 1 };
enum { BT_XBOX = 0, BT_PS4 = 1, BT_PS5 = 2 };

static struct {
    uint8_t wifi_mode;
    uint8_t ap_channel;
    bool bt_enabled;
    uint8_t bt_profile;   /* BT_XBOX or BT_PS4 */
    char sta_ssid[33];
    char sta_pass[65];
    char ap_ssid[33];
    char ap_pass[65];
    char name[32];
    char bt_name[32];
    bool from_installer;
} cfg;

static uint32_t crc32_calc(const uint8_t *data, size_t len)
{
    uint32_t crc = 0xFFFFFFFF;
    for (size_t i = 0; i < len; i++) {
        crc ^= data[i];
        for (int k = 0; k < 8; k++) crc = (crc >> 1) ^ (0xEDB88320 & (0 - (crc & 1)));
    }
    return ~crc;
}

/* copies a NUL-terminated field of at most size-1 characters */
static void copy_field(char *dst, size_t size, const uint8_t *src)
{
    memcpy(dst, src, size - 1);
    dst[size - 1] = 0;
}

static void set_default_settings()
{
    uint64_t chip = ESP.getEfuseMac();
    cfg.wifi_mode = VIC_WIFI_AP;
    cfg.ap_channel = DEFAULT_AP_CHANNEL;
    cfg.bt_enabled = DEFAULT_BT_ENABLED;
    cfg.bt_profile = BT_XBOX;
    cfg.sta_ssid[0] = 0;
    cfg.sta_pass[0] = 0;
    snprintf(cfg.ap_ssid, sizeof(cfg.ap_ssid), "VitaIControl-%02X%02X",
             (unsigned) ((chip >> 32) & 0xFF), (unsigned) ((chip >> 40) & 0xFF));
    strlcpy(cfg.ap_pass, DEFAULT_AP_PASSWORD, sizeof(cfg.ap_pass));
    strlcpy(cfg.name, DEFAULT_NAME, sizeof(cfg.name));
    strlcpy(cfg.bt_name, DEFAULT_BT_NAME, sizeof(cfg.bt_name));
    cfg.from_installer = false;
}

static void load_settings()
{
    set_default_settings();

    uint8_t b[VICFG_SIZE];
    const esp_partition_t *part = esp_partition_find_first(ESP_PARTITION_TYPE_DATA,
                                                           (esp_partition_subtype_t) VICFG_SUBTYPE, "vicfg");
    esp_err_t err = part ? esp_partition_read(part, 0, b, sizeof(b))
                         : esp_flash_read(esp_flash_default_chip, b, VICFG_OFFSET, sizeof(b));
    if (err != ESP_OK) return;
    if (memcmp(b, "VICFG01", 8) != 0) {
        Serial.println("VitaIControl: no settings from the installer, default access point");
        return;
    }
    uint32_t crc = (uint32_t) b[508] | (uint32_t) b[509] << 8 | (uint32_t) b[510] << 16 | (uint32_t) b[511] << 24;
    if (crc != crc32_calc(b, 508)) {
        Serial.println("VitaIControl: settings damaged (CRC), default access point");
        return;
    }
    cfg.wifi_mode = b[8] == VIC_WIFI_JOIN ? VIC_WIFI_JOIN : VIC_WIFI_AP;
    if (b[9] >= 1 && b[9] <= 13) cfg.ap_channel = b[9];
    cfg.bt_enabled = b[10] != 0;
    cfg.bt_profile = b[11] == BT_PS4 ? BT_PS4 : b[11] == BT_PS5 ? BT_PS5 : BT_XBOX;
    if (cfg.bt_profile == BT_PS4) strlcpy(cfg.bt_name, "Wireless Controller", sizeof(cfg.bt_name));
    if (cfg.bt_profile == BT_PS5) strlcpy(cfg.bt_name, "DualSense Wireless Controller", sizeof(cfg.bt_name));
    copy_field(cfg.sta_ssid, sizeof(cfg.sta_ssid), b + 12);
    copy_field(cfg.sta_pass, sizeof(cfg.sta_pass), b + 45);
    if (b[110]) copy_field(cfg.ap_ssid, sizeof(cfg.ap_ssid), b + 110);
    copy_field(cfg.ap_pass, sizeof(cfg.ap_pass), b + 143);
    if (b[208]) copy_field(cfg.name, sizeof(cfg.name), b + 208);
    if (b[240]) copy_field(cfg.bt_name, sizeof(cfg.bt_name), b + 240);
    /* a WPA2 password has 8 characters at least: otherwise an open network */
    size_t ap_len = strlen(cfg.ap_pass);
    if (ap_len > 0 && ap_len < 8) cfg.ap_pass[0] = 0;
    if (cfg.wifi_mode == VIC_WIFI_JOIN && !cfg.sta_ssid[0]) cfg.wifi_mode = VIC_WIFI_AP;
    cfg.from_installer = true;
}

/* ------------------------------------------------------------------ */
/* DualShock 4 (USB) report descriptor: the real layout of report 0x01  */
/* and the feature reports hosts ask for                               */
/* ------------------------------------------------------------------ */

static const uint8_t ds4_descriptor[] = {
    0x05, 0x01,       /* Usage Page (Generic Desktop) */
    0x09, 0x05,       /* Usage (Game Pad) */
    0xA1, 0x01,       /* Collection (Application) */
    0x85, 0x01,       /*   Report ID 1 */
    0x09, 0x30, 0x09, 0x31, 0x09, 0x32, 0x09, 0x35,   /* X Y Z Rz */
    0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x04, 0x81, 0x02,
    0x09, 0x39,       /*   Hat switch */
    0x15, 0x00, 0x25, 0x07, 0x35, 0x00, 0x46, 0x3B, 0x01, 0x65, 0x14,
    0x75, 0x04, 0x95, 0x01, 0x81, 0x42,
    0x65, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x0E,               /* 14 buttons */
    0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x0E, 0x81, 0x02,
    0x06, 0x00, 0xFF, 0x09, 0x20,                     /* 6-bit counter */
    0x75, 0x06, 0x95, 0x01, 0x15, 0x00, 0x25, 0x7F, 0x81, 0x02,
    0x05, 0x01, 0x09, 0x33, 0x09, 0x34,               /* L2 / R2 */
    0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x02, 0x81, 0x02,
    0x06, 0x00, 0xFF, 0x09, 0x21, 0x95, 0x36, 0x81, 0x02, /* 54 bytes: sensors, touch */
    0x85, 0x05, 0x09, 0x22, 0x95, 0x1F, 0x91, 0x02,   /* output 0x05: rumble, light bar */
    0x85, 0x04, 0x09, 0x23, 0x95, 0x24, 0xB1, 0x02,
    0x85, 0x02, 0x09, 0x24, 0x95, 0x24, 0xB1, 0x02,   /* feature 0x02: calibration */
    0x85, 0x08, 0x09, 0x25, 0x95, 0x03, 0xB1, 0x02,
    0x85, 0x10, 0x09, 0x26, 0x95, 0x04, 0xB1, 0x02,
    0x85, 0x11, 0x09, 0x27, 0x95, 0x02, 0xB1, 0x02,
    0x85, 0x12, 0x06, 0x02, 0xFF, 0x09, 0x21, 0x95, 0x0F, 0xB1, 0x02, /* 0x12: MAC addresses */
    0x85, 0x13, 0x09, 0x22, 0x95, 0x16, 0xB1, 0x02,
    0x85, 0x14, 0x06, 0x05, 0xFF, 0x09, 0x20, 0x95, 0x10, 0xB1, 0x02,
    0x85, 0x15, 0x09, 0x21, 0x95, 0x2C, 0xB1, 0x02,
    0x06, 0x80, 0xFF,
    0x85, 0x81, 0x09, 0x21, 0x95, 0x06, 0xB1, 0x02,   /* 0x81: MAC address */
    0x85, 0xA3, 0x09, 0x43, 0x95, 0x30, 0xB1, 0x02,   /* 0xA3: firmware information */
    0xC0,
};

static const struct { uint8_t id; uint8_t size; } feature_sizes[] = {
    { 0x02, 36 }, { 0x04, 36 }, { 0x08, 3 }, { 0x10, 4 }, { 0x11, 2 }, { 0x12, 15 },
    { 0x13, 22 }, { 0x14, 16 }, { 0x15, 44 }, { 0x81, 6 }, { 0xA3, 48 },
};

/* ------------------------------------------------------------------ */
/* Xbox Wireless Controller (Series X|S, Bluetooth LE firmware 5.x)     */
/* input report 0x01, 16 bytes:                                         */
/*   0-7  sticks X Y Z Rz (0..65535)    8-9 brake (LT)  10-11 accel (RT)*/
/*   12   hat (1..8, 0 = released)      13-14 15 buttons   15 share     */
/* output report 0x03: rumble (8 bytes, ignored: the Vita has no motor) */
/* ------------------------------------------------------------------ */

static const uint8_t xbox_descriptor[] = {
    0x05, 0x01, 0x09, 0x05, 0xA1, 0x01,               /* Game Pad */
    0x85, 0x01,                                       /*   Report ID 1 */
    0x09, 0x01, 0xA1, 0x00,                           /*   Pointer, Physical */
    0x09, 0x30, 0x09, 0x31,                           /*     X Y */
    0x15, 0x00, 0x27, 0xFF, 0xFF, 0x00, 0x00, 0x95, 0x02, 0x75, 0x10, 0x81, 0x02,
    0xC0,
    0x09, 0x01, 0xA1, 0x00,
    0x09, 0x32, 0x09, 0x35,                           /*     Z Rz */
    0x15, 0x00, 0x27, 0xFF, 0xFF, 0x00, 0x00, 0x95, 0x02, 0x75, 0x10, 0x81, 0x02,
    0xC0,
    0x05, 0x02, 0x09, 0xC5,                           /*   Brake (LT), 10 bits */
    0x15, 0x00, 0x26, 0xFF, 0x03, 0x95, 0x01, 0x75, 0x0A, 0x81, 0x02,
    0x15, 0x00, 0x25, 0x00, 0x75, 0x06, 0x95, 0x01, 0x81, 0x03,
    0x05, 0x02, 0x09, 0xC4,                           /*   Accelerator (RT), 10 bits */
    0x15, 0x00, 0x26, 0xFF, 0x03, 0x95, 0x01, 0x75, 0x0A, 0x81, 0x02,
    0x15, 0x00, 0x25, 0x00, 0x75, 0x06, 0x95, 0x01, 0x81, 0x03,
    0x05, 0x01, 0x09, 0x39,                           /*   Hat switch */
    0x15, 0x01, 0x25, 0x08, 0x35, 0x00, 0x46, 0x3B, 0x01, 0x66, 0x14, 0x00,
    0x75, 0x04, 0x95, 0x01, 0x81, 0x42,
    0x75, 0x04, 0x95, 0x01, 0x15, 0x00, 0x25, 0x00, 0x35, 0x00, 0x45, 0x00, 0x65, 0x00, 0x81, 0x03,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x0F,               /*   15 buttons */
    0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x0F, 0x81, 0x02,
    0x15, 0x00, 0x25, 0x00, 0x75, 0x01, 0x95, 0x01, 0x81, 0x03,
    0x05, 0x0C, 0x0A, 0xB2, 0x00,                     /*   Record (Share button) */
    0x15, 0x00, 0x25, 0x01, 0x95, 0x01, 0x75, 0x01, 0x81, 0x02,
    0x15, 0x00, 0x25, 0x00, 0x75, 0x07, 0x95, 0x01, 0x81, 0x03,
    0x05, 0x0F, 0x09, 0x21, 0x85, 0x03, 0xA1, 0x02,   /*   output 0x03: Set Effect Report */
    0x09, 0x97, 0x15, 0x00, 0x25, 0x01, 0x75, 0x04, 0x95, 0x01, 0x91, 0x02,   /* DC enable actuators */
    0x15, 0x00, 0x25, 0x00, 0x75, 0x04, 0x95, 0x01, 0x91, 0x03,
    0x09, 0x70, 0x15, 0x00, 0x25, 0x64, 0x75, 0x08, 0x95, 0x04, 0x91, 0x02,   /* magnitudes */
    0x09, 0x50, 0x66, 0x01, 0x10, 0x55, 0x0E, 0x15, 0x00, 0x26, 0xFF, 0x00,   /* duration */
    0x75, 0x08, 0x95, 0x01, 0x91, 0x02,
    0x09, 0xA7, 0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x01, 0x91, 0x02, /* start delay */
    0x65, 0x00, 0x55, 0x00,
    0x09, 0x7C, 0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x01, 0x91, 0x02, /* loop count */
    0xC0,
    0xC0,
};

/* ------------------------------------------------------------------ */
/* DualSense (PS5, USB layout), for the experimental Bluetooth LE mode  */
/* input report 0x01, 63 bytes:                                         */
/*   0-5 X Y Z Rz L2 R2   6 counter   7-10 hat, buttons   15-26 motion  */
/*   27-30 timestamp   32-39 touch   52 battery                         */
/* ------------------------------------------------------------------ */

static const uint8_t ds5_descriptor[] = {
    0x05, 0x01, 0x09, 0x05, 0xA1, 0x01,               /* Game Pad */
    0x85, 0x01,                                       /*   Report ID 1 */
    0x09, 0x30, 0x09, 0x31, 0x09, 0x32, 0x09, 0x35, 0x09, 0x33, 0x09, 0x34,  /* X Y Z Rz Rx Ry */
    0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x06, 0x81, 0x02,
    0x06, 0x00, 0xFF, 0x09, 0x20, 0x95, 0x01, 0x81, 0x02,   /* counter */
    0x05, 0x01, 0x09, 0x39,                           /*   hat */
    0x15, 0x00, 0x25, 0x07, 0x35, 0x00, 0x46, 0x3B, 0x01, 0x65, 0x14,
    0x75, 0x04, 0x95, 0x01, 0x81, 0x42,
    0x65, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x0F,               /*   15 buttons */
    0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x0F, 0x81, 0x02,
    0x06, 0x00, 0xFF, 0x09, 0x21, 0x95, 0x0D, 0x81, 0x02,
    0x06, 0x00, 0xFF, 0x09, 0x22, 0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x34, 0x81, 0x02, /* 52 bytes */
    0x85, 0x02, 0x09, 0x23, 0x95, 0x2F, 0x91, 0x02,   /*   output 0x02: rumble, lights */
    0x85, 0x05, 0x09, 0x33, 0x95, 0x28, 0xB1, 0x02,   /*   feature 0x05: calibration */
    0x85, 0x08, 0x09, 0x34, 0x95, 0x2F, 0xB1, 0x02,
    0x85, 0x09, 0x09, 0x24, 0x95, 0x13, 0xB1, 0x02,   /*   feature 0x09: pairing info (address) */
    0x85, 0x0A, 0x09, 0x25, 0x95, 0x1A, 0xB1, 0x02,
    0x85, 0x20, 0x09, 0x26, 0x95, 0x3F, 0xB1, 0x02,   /*   feature 0x20: firmware information */
    0x85, 0x21, 0x09, 0x27, 0x95, 0x04, 0xB1, 0x02,
    0x85, 0x22, 0x09, 0x40, 0x95, 0x3F, 0xB1, 0x02,
    0xC0,
};

static const struct { uint8_t id; uint8_t size; } ds5_feature_sizes[] = {
    { 0x05, 40 }, { 0x08, 47 }, { 0x09, 19 }, { 0x0A, 26 }, { 0x20, 63 }, { 0x21, 4 }, { 0x22, 63 },
};

#define XBOX_VENDOR_ID  0x045E
#define XBOX_PRODUCT_ID 0x0B13
#define XBOX_VERSION    0x0509
#define XBOX_REPORT_LEN 16

/* ------------------------------------------------------------------ */
/* packet from the Vita                                                */
/* ------------------------------------------------------------------ */

/* "AVP2": buttons (SceCtrl), sticks, touch (rear pad zones, HOME/CAPTURE,
 * swap options), flags (bit 0: the sender is in the foreground), signed */
typedef avsec_pad_packet_t pad_packet_t;

/* SceCtrl */
enum {
    VITA_SELECT = 0x0001, VITA_L3 = 0x0002, VITA_R3 = 0x0004, VITA_START = 0x0008,
    VITA_UP = 0x0010, VITA_RIGHT = 0x0020, VITA_DOWN = 0x0040, VITA_LEFT = 0x0080,
    VITA_L = 0x0100, VITA_R = 0x0200, VITA_L1 = 0x0400, VITA_R1 = 0x0800,
    VITA_TRIANGLE = 0x1000, VITA_CIRCLE = 0x2000, VITA_CROSS = 0x4000, VITA_SQUARE = 0x8000,
};
/* vita-ns-controller touch_map.h */
enum {
    TOUCH_ZL = 1 << 0, TOUCH_L3 = 1 << 1, TOUCH_HOME = 1 << 2, TOUCH_CAPTURE = 1 << 3,
    TOUCH_R3 = 1 << 4, TOUCH_ZR = 1 << 5, TOUCH_SWAP_LEFT = 1 << 6, TOUCH_SWAP_RIGHT = 1 << 7,
};

/* ------------------------------------------------------------------ */

USBHID HID;
WiFiUDP data_udp, discovery_udp;
Preferences prefs;

static uint8_t controller_mac[6];
static pad_packet_t state;            /* last accepted packet */
static bool have_state;
static uint32_t last_packet_ms;
static uint8_t paired_key[AVSEC_KEY_LEN];   /* the paired Vita's key */
static uint8_t paired_id[AVSEC_ID_LEN];
static avsec_replay_t replay;
static bool paired;
static IPAddress vita_ip;
static uint16_t vita_port;
static uint32_t last_status_ms, last_report_us, last_rejected_status_ms;

/* why the Wi-Fi connection failed (ESP-IDF reason code), shown by the LED */
static volatile uint16_t wifi_reason;
static uint32_t wifi_started_ms;
static bool wifi_low_power;

enum { WIFI_FAIL_NONE, WIFI_FAIL_NOT_FOUND, WIFI_FAIL_PASSWORD, WIFI_FAIL_OTHER };

static uint8_t report_counter;
static uint16_t sensor_timestamp;
static uint32_t packets_ok, packets_rejected, reports_sent, outputs_received;
static uint32_t gaps, max_gap_ms;   /* silences of the Vita longer than 100 ms (diagnosis) */
static uint32_t window_gap, prev_window_gap, window_start_ms;   /* longest wait, per 5 s window */

/* Bluetooth LE (Xbox) */
static bool ble_started;
static bool ble_wanted;                /* Bluetooth on in the settings, not started yet */
#define BLE_START_DELAY_MS 4000        /* time for a USB host to show up */
static volatile int ble_clients;
static BLEHIDDevice *xbox_hid;
static BLECharacteristic xbox_input;
static uint8_t xbox_last[XBOX_REPORT_LEN];
static uint8_t ps4_last[11];
static uint32_t xbox_last_ms;
static uint32_t ble_reports_sent;

/* ------------------------------------------------------------------ */
/* Wi-Fi                                                               */
/* ------------------------------------------------------------------ */

/* Connect, accepting what recent boxes (Freebox Ultra/Pop, Wi-Fi 6/7) ask
 * for: WPA3 "hash-to-element" as well as the older method, protected
 * management frames, and old WPA/TKIP networks too. */
static void wifi_connect()
{
    WiFi.setMinSecurity(WIFI_AUTH_WPA_PSK);
    WiFi.begin(cfg.sta_ssid, cfg.sta_pass);
    wifi_config_t conf;
    if (esp_wifi_get_config(WIFI_IF_STA, &conf) == ESP_OK) {
        conf.sta.sae_pwe_h2e = WPA3_SAE_PWE_BOTH;
        conf.sta.pmf_cfg.capable = true;
        conf.sta.pmf_cfg.required = false;
        conf.sta.threshold.authmode = WIFI_AUTH_WPA_PSK;
        esp_wifi_disconnect();
        if (esp_wifi_set_config(WIFI_IF_STA, &conf) == ESP_OK) esp_wifi_connect();
        else WiFi.begin(cfg.sta_ssid, cfg.sta_pass);
    }
}

static int wifi_fail_kind()
{
    switch (wifi_reason) {
    case 0: return WIFI_FAIL_NONE;
    case 201: case 210: case 211: case 212:   /* no AP found (name, 5 GHz only, security, signal) */
        return WIFI_FAIL_NOT_FOUND;
    case 14: case 15: case 202: case 204:   /* MIC failure / 4-way handshake: password */
        return WIFI_FAIL_PASSWORD;
    default: return WIFI_FAIL_OTHER;
    }
}

static void wifi_start()
{
    WiFi.setHostname("vitaicontrol");
    if (cfg.wifi_mode == VIC_WIFI_AP) {
        WiFi.mode(WIFI_AP);
        bool ok = WiFi.softAP(cfg.ap_ssid, cfg.ap_pass[0] ? cfg.ap_pass : nullptr, cfg.ap_channel, 0, 4);
        Serial.printf("access point \"%s\" (%s), channel %u: %s, address %s\n", cfg.ap_ssid,
                      cfg.ap_pass[0] ? "WPA2" : "open", (unsigned) cfg.ap_channel, ok ? "ok" : "FAILED",
                      WiFi.softAPIP().toString().c_str());
    } else {
        WiFi.mode(WIFI_STA);
        WiFi.setAutoReconnect(true);
        WiFi.onEvent([](WiFiEvent_t event, WiFiEventInfo_t info) {
            (void) event;
            wifi_reason = info.wifi_sta_disconnected.reason;
        }, ARDUINO_EVENT_WIFI_STA_DISCONNECTED);
        WiFi.onEvent([](WiFiEvent_t event, WiFiEventInfo_t info) {
            (void) event; (void) info;
            wifi_reason = 0;
        }, ARDUINO_EVENT_WIFI_STA_GOT_IP);
        wifi_connect();
        wifi_started_ms = millis();
    }
    /* Wi-Fi power saving delays (and bunches up) the Vita's packets, which
     * makes buttons repeat; it is only turned on if Bluetooth starts */
    WiFi.setSleep(WIFI_PS_NONE);
}

static bool wifi_ready()
{
    return cfg.wifi_mode == VIC_WIFI_AP || WiFi.status() == WL_CONNECTED;
}

/* ------------------------------------------------------------------ */
/* wired: DualShock 4 over USB                                         */
/* ------------------------------------------------------------------ */

class DS4Device : public USBHIDDevice {
public:
    DS4Device()
    {
        static bool added = false;
        if (!added) {
            added = true;
            HID.addDevice(this, sizeof(ds4_descriptor));
        }
    }

    uint16_t _onGetDescriptor(uint8_t *buffer) override
    {
        memcpy(buffer, ds4_descriptor, sizeof(ds4_descriptor));
        return sizeof(ds4_descriptor);
    }

    /* buffer excludes the report id (TinyUSB adds it) */
    uint16_t _onGetFeature(uint8_t report_id, uint8_t *buffer, uint16_t len) override
    {
        uint8_t data[64];
        uint16_t size = feature_report(report_id, data);
        if (!size) return 0;
        if (size > len) size = len;
        memcpy(buffer, data, size);
        Serial.printf("usb: feature 0x%02X -> %u bytes\n", report_id, (unsigned) size);
        return size;
    }

    void _onSetFeature(uint8_t report_id, const uint8_t *buffer, uint16_t len) override
    {
        (void) buffer;
        Serial.printf("usb: set feature 0x%02X (%u bytes)\n", report_id, (unsigned) len);
    }

    void _onOutput(uint8_t report_id, const uint8_t *buffer, uint16_t len) override
    {
        (void) report_id; (void) buffer; (void) len;
        outputs_received++;   /* rumble / light bar: the Vita has neither */
    }

    static void put_le16(uint8_t *p, int16_t v)
    {
        p[0] = (uint8_t) v;
        p[1] = (uint8_t) ((uint16_t) v >> 8);
    }

    static uint16_t feature_report(uint8_t id, uint8_t *out)
    {
        uint8_t size = 0;
        for (auto &f : feature_sizes)
            if (f.id == id) size = f.size;
        if (!size) return 0;
        memset(out, 0, size);

        switch (id) {
        case 0x02:   /* calibration, USB order: bias, pitch+/-, yaw+/-, roll+/-, speed, accel */
            put_le16(out + 6, 8192);  put_le16(out + 8, -8192);
            put_le16(out + 10, 8192); put_le16(out + 12, -8192);
            put_le16(out + 14, 8192); put_le16(out + 16, -8192);
            put_le16(out + 18, 540);  put_le16(out + 20, 540);
            put_le16(out + 22, 8192); put_le16(out + 24, -8192);
            put_le16(out + 26, 8192); put_le16(out + 28, -8192);
            put_le16(out + 30, 8192); put_le16(out + 32, -8192);
            break;
        case 0x12:   /* controller MAC (reversed), 08 25 00, host MAC */
            for (int i = 0; i < 6; i++) out[i] = controller_mac[5 - i];
            out[6] = 0x08; out[7] = 0x25; out[8] = 0x00;
            break;
        case 0x81:
            for (int i = 0; i < 6; i++) out[i] = controller_mac[5 - i];
            break;
        case 0xA3: { /* firmware information */
            static const char date[] = "Sep 21 2018";
            static const char time[] = "04:50:51";
            memcpy(out, date, sizeof(date) - 1);
            memcpy(out + 16, time, sizeof(time) - 1);
            out[32] = 0x01;          /* hardware version */
            out[40] = 0x01;          /* firmware version */
            out[41] = 0x08;
            break;
        }
        default:
            break;
        }
        return size;
    }
};

DS4Device ds4;

/* ------------------------------------------------------------------ */
/* Vita state -> controls                                              */
/* ------------------------------------------------------------------ */

static void read_controls(Controls &c, bool neutral)
{
    memset(&c, 0, sizeof(c));
    c.lx = c.ly = c.rx = c.ry = 128;
    if (neutral) return;
    uint32_t b = state.buttons;
    uint8_t t = state.touch;
    c.lx = state.lx; c.ly = state.ly; c.rx = state.rx; c.ry = state.ry;
    c.up = b & VITA_UP; c.down = b & VITA_DOWN; c.left = b & VITA_LEFT; c.right = b & VITA_RIGHT;
    c.cross = b & VITA_CROSS; c.circle = b & VITA_CIRCLE; c.square = b & VITA_SQUARE; c.triangle = b & VITA_TRIANGLE;
    /* L / R shoulders, rear pad zones for L2 / R2; swap options as in AirVita */
    c.l1 = b & (VITA_L | VITA_L1); c.l2 = t & TOUCH_ZL;
    c.r1 = b & (VITA_R | VITA_R1); c.r2 = t & TOUCH_ZR;
    if (t & TOUCH_SWAP_LEFT) { bool x = c.l1; c.l1 = c.l2; c.l2 = x; }
    if (t & TOUCH_SWAP_RIGHT) { bool x = c.r1; c.r1 = c.r2; c.r2 = x; }
    c.l3 = (b & VITA_L3) || (t & TOUCH_L3);
    c.r3 = (b & VITA_R3) || (t & TOUCH_R3);
    c.select = b & VITA_SELECT; c.start = b & VITA_START;
    c.home = t & TOUCH_HOME; c.capture = t & TOUCH_CAPTURE;
}


/* one bit per control, to count presses (diagnosis shown by the Vita app) */
static uint32_t controls_mask(const Controls &c)
{
    const bool bits[] = { c.up, c.down, c.left, c.right, c.cross, c.circle, c.square, c.triangle,
                          c.l1, c.r1, c.l2, c.r2, c.l3, c.r3, c.select, c.start, c.home, c.capture };
    uint32_t m = 0;
    for (unsigned i = 0; i < sizeof(bits) / sizeof(bits[0]); i++)
        if (bits[i]) m |= 1u << i;
    return m;
}

static uint32_t presses_in, presses_out, mask_in_prev, mask_out_prev;

/* presses not yet seen by the host. With Bluetooth on, Wi-Fi power saving
 * delivers the Vita's packets in bunches: a press and its release can arrive
 * together, and only the last state would reach the host. A press stays here
 * until one report has carried it. */
static uint32_t held_mask;

static void apply_mask(Controls &c, uint32_t m)
{
    bool *bits[] = { &c.up, &c.down, &c.left, &c.right, &c.cross, &c.circle, &c.square, &c.triangle,
                     &c.l1, &c.r1, &c.l2, &c.r2, &c.l3, &c.r3, &c.select, &c.start, &c.home, &c.capture };
    for (unsigned i = 0; i < sizeof(bits) / sizeof(bits[0]); i++)
        if (m & (1u << i)) *bits[i] = true;
    /* opposite directions: the held one wins */
    if ((m & 1) && !(m & 2)) c.down = false;
    if ((m & 2) && !(m & 1)) c.up = false;
    if ((m & 4) && !(m & 8)) c.right = false;
    if ((m & 8) && !(m & 4)) c.left = false;
}

/* 0 = up, clockwise, 8 = released (DualShock 4) */
static uint8_t dpad_hat(const Controls &c)
{
    if (c.up && c.right) return 1;
    if (c.down && c.right) return 3;
    if (c.down && c.left) return 5;
    if (c.up && c.left) return 7;
    if (c.up) return 0;
    if (c.right) return 2;
    if (c.down) return 4;
    if (c.left) return 6;
    return 8;
}

/* DS4 input report 0x01, 63 bytes after the report id */
static void build_ds4_report(uint8_t *r, const Controls &c)
{
    memset(r, 0, 63);
    r[0] = c.lx; r[1] = c.ly; r[2] = c.rx; r[3] = c.ry;

    uint8_t b0 = dpad_hat(c);
    if (c.square) b0 |= 0x10;
    if (c.cross) b0 |= 0x20;
    if (c.circle) b0 |= 0x40;
    if (c.triangle) b0 |= 0x80;
    r[4] = b0;

    uint8_t b1 = 0;
    if (c.l1) b1 |= 0x01;
    if (c.r1) b1 |= 0x02;
    if (c.l2) b1 |= 0x04;
    if (c.r2) b1 |= 0x08;
    if (c.select) b1 |= 0x10;                              /* Share */
    if (c.start) b1 |= 0x20;                               /* Options */
    if (c.l3) b1 |= 0x40;
    if (c.r3) b1 |= 0x80;
    r[5] = b1;

    uint8_t b2 = (uint8_t) (report_counter << 2);
    if (c.home) b2 |= 0x01;                                /* PS */
    if (c.capture) b2 |= 0x02;                             /* touchpad click */
    r[6] = b2;

    r[7] = c.l2 ? 0xFF : 0x00;                             /* L2 analog */
    r[8] = c.r2 ? 0xFF : 0x00;                             /* R2 analog */
    r[9] = (uint8_t) sensor_timestamp;
    r[10] = (uint8_t) (sensor_timestamp >> 8);
    /* gyro 0, accelerometer: resting flat, 1 g */
    r[19] = (uint8_t) 8192;
    r[20] = (uint8_t) (8192 >> 8);
    r[29] = 0x1A;                                          /* cable connected, battery 10/10 */
    r[32] = 1;                                             /* one touch report */
    r[33] = report_counter;
    r[34] = 0x80;                                          /* finger 1 up */
    r[38] = 0x80;                                          /* finger 2 up */
}

/* Xbox input report 0x01 (16 bytes) */
static void build_xbox_report(uint8_t *r, const Controls &c)
{
    memset(r, 0, XBOX_REPORT_LEN);
    const uint16_t axes[4] = { (uint16_t) (c.lx * 257), (uint16_t) (c.ly * 257),
                               (uint16_t) (c.rx * 257), (uint16_t) (c.ry * 257) };
    for (int i = 0; i < 4; i++) {
        r[2 * i] = (uint8_t) axes[i];
        r[2 * i + 1] = (uint8_t) (axes[i] >> 8);
    }
    uint16_t lt = c.l2 ? 1023 : 0, rt = c.r2 ? 1023 : 0;
    r[8] = (uint8_t) lt;  r[9] = (uint8_t) (lt >> 8);
    r[10] = (uint8_t) rt; r[11] = (uint8_t) (rt >> 8);

    uint8_t hat = dpad_hat(c);                             /* Xbox: 1 = up ... 8, 0 = released */
    r[12] = hat == 8 ? 0 : hat + 1;

    /* Xbox layout: A=cross B=circle X=square Y=triangle (same positions) */
    uint16_t buttons = 0;
    if (c.cross) buttons |= 1 << 0;                        /* A */
    if (c.circle) buttons |= 1 << 1;                       /* B */
    if (c.square) buttons |= 1 << 3;                       /* X */
    if (c.triangle) buttons |= 1 << 4;                     /* Y */
    if (c.l1) buttons |= 1 << 6;                           /* LB */
    if (c.r1) buttons |= 1 << 7;                           /* RB */
    if (c.select) buttons |= 1 << 10;                      /* View */
    if (c.start) buttons |= 1 << 11;                       /* Menu */
    if (c.home) buttons |= 1 << 12;                        /* Xbox */
    if (c.l3) buttons |= 1 << 13;                          /* left stick */
    if (c.r3) buttons |= 1 << 14;                          /* right stick */
    r[13] = (uint8_t) buttons;
    r[14] = (uint8_t) (buttons >> 8);
    r[15] = c.capture ? 0x01 : 0x00;                       /* Share */
}

/* DualSense input report 0x01 (63 bytes) */
static void build_ds5_report(uint8_t *r, const Controls &c, uint8_t counter, uint32_t timestamp)
{
    memset(r, 0, 63);
    r[0] = c.lx; r[1] = c.ly; r[2] = c.rx; r[3] = c.ry;
    r[4] = c.l2 ? 0xFF : 0x00;
    r[5] = c.r2 ? 0xFF : 0x00;
    r[6] = counter;
    uint8_t b0 = dpad_hat(c);
    if (c.square) b0 |= 0x10;
    if (c.cross) b0 |= 0x20;
    if (c.circle) b0 |= 0x40;
    if (c.triangle) b0 |= 0x80;
    r[7] = b0;
    uint8_t b1 = 0;
    if (c.l1) b1 |= 0x01;
    if (c.r1) b1 |= 0x02;
    if (c.l2) b1 |= 0x04;
    if (c.r2) b1 |= 0x08;
    if (c.select) b1 |= 0x10;                              /* Create */
    if (c.start) b1 |= 0x20;                               /* Options */
    if (c.l3) b1 |= 0x40;
    if (c.r3) b1 |= 0x80;
    r[8] = b1;
    r[9] = (c.home ? 0x01 : 0) | (c.capture ? 0x02 : 0);   /* PS, touchpad click */
    r[23] = (uint8_t) 8192;                                /* accelerometer Y: 1 g */
    r[24] = (uint8_t) (8192 >> 8);
    r[27] = (uint8_t) timestamp;
    r[28] = (uint8_t) (timestamp >> 8);
    r[29] = (uint8_t) (timestamp >> 16);
    r[30] = (uint8_t) (timestamp >> 24);
    r[32] = 0x80;                                          /* finger 1 up */
    r[36] = 0x80;                                          /* finger 2 up */
    r[52] = 0x09;                                          /* battery 90 %, not charging */
}

static uint16_t ds5_feature_report(uint8_t id, uint8_t *out)
{
    uint8_t size = 0;
    for (auto &f : ds5_feature_sizes)
        if (f.id == id) size = f.size;
    if (!size) return 0;
    memset(out, 0, size);
    auto put16 = [&](int at, int16_t v) { out[at] = (uint8_t) v; out[at + 1] = (uint8_t) ((uint16_t) v >> 8); };
    switch (id) {
    case 0x05:   /* calibration: bias, pitch+/-, yaw+/-, roll+/-, speed, accel */
        put16(6, 8192);  put16(8, -8192);
        put16(10, 8192); put16(12, -8192);
        put16(14, 8192); put16(16, -8192);
        put16(18, 540);  put16(20, 540);
        put16(22, 8192); put16(24, -8192);
        put16(26, 8192); put16(28, -8192);
        put16(30, 8192); put16(32, -8192);
        break;
    case 0x09:   /* controller address (reversed) */
        for (int i = 0; i < 6; i++) out[i] = controller_mac[5 - i];
        break;
    case 0x20: { /* firmware information */
        static const char date[] = "Jun 23 2023";
        static const char time[] = "11:32:24";
        memcpy(out, date, sizeof(date) - 1);
        memcpy(out + 11, time, sizeof(time) - 1);
        put16(23, 0x0001);   /* hardware info */
        put16(27, 0x0110);   /* firmware version */
        put16(43, 0x0110);   /* update version */
        break;
    }
    default:
        break;
    }
    return size;
}

/* ------------------------------------------------------------------ */
/* wireless: Xbox Wireless Controller over Bluetooth LE                */
/* ------------------------------------------------------------------ */

/* HID over GATT: the reports must need an encrypted link. The core's
 * BLEHIDDevice leaves them open; hosts then never start pairing on their
 * own: macOS never finishes connecting, Android connects but ignores the
 * reports. A read of a protected report makes the host pair (bond), as with
 * a real controller. */
static void hid_require_encryption(BLECharacteristic chr, BLEPermission perms)
{
    chr.setPermissions(perms);
    BLEDescriptor ref = chr.getDescriptor(BLEUUID::from16(0x2908));   /* Report Reference */
    if (ref) ref.setPermissions(BLEPermission::ReadEncrypted);
}

static void ble_start()
{
    BTStatus st = BLE.begin(cfg.bt_name);
    if (!st) {
        Serial.printf("bluetooth: start failed (%s)\n", st.toString());
        return;
    }
    BLESecurity sec = BLE.getSecurity();
    sec.setIOCapability(BLEIOCapability::NoInputNoOutput);
    sec.setAuthenticationMode(true, false, true);   /* bonding, "just works", secure connections */

    BLEServer server = BLE.createServer();
    server.onConnect([](BLEServer &, const BLEConnInfo &conn) {
        ble_clients = ble_clients + 1;
        Serial.printf("bluetooth: %s connected\n", conn.getAddress().toString().c_str());
    });
    server.onDisconnect([](BLEServer &, const BLEConnInfo &, uint8_t reason) {
        if (ble_clients > 0) ble_clients = ble_clients - 1;
        Serial.printf("bluetooth: disconnected (reason 0x%02X)\n", (unsigned) reason);
        BLE.startAdvertising();
    });

    xbox_hid = new BLEHIDDevice(server);
    if (cfg.bt_profile == BT_PS5) {
        /* experimental: a DualSense (USB layout) over Bluetooth LE. A real
         * DualSense only uses classic Bluetooth. */
        xbox_hid->manufacturer("Sony Interactive Entertainment");
        xbox_hid->pnp(0x02, 0x054C, 0x0CE6, 0x0100);
        xbox_hid->hidInfo(0x00, 0x01);
        xbox_hid->reportMap(ds5_descriptor, sizeof(ds5_descriptor));
        xbox_hid->setBatteryLevel(90);
        xbox_input = xbox_hid->inputReport(1);
        BLECharacteristic output = xbox_hid->outputReport(2);
        hid_require_encryption(output, BLEPermission::ReadWriteEncrypted);
        for (auto &f : ds5_feature_sizes) {
            uint8_t data[64];
            uint16_t size = ds5_feature_report(f.id, data);
            BLECharacteristic feature = xbox_hid->featureReport(f.id);
            feature.setValue(data, size);
            hid_require_encryption(feature, BLEPermission::ReadWriteEncrypted);
        }
    } else if (cfg.bt_profile == BT_PS4) {
        /* experimental: the wired DualShock 4 (descriptor, feature reports)
         * over Bluetooth LE. A real DS4 only uses classic Bluetooth, so the
         * host may not take it for a PS4 controller. */
        xbox_hid->manufacturer("Sony Interactive Entertainment");
        xbox_hid->pnp(0x02, 0x054C, 0x09CC, 0x0100);
        xbox_hid->hidInfo(0x00, 0x01);
        xbox_hid->reportMap(ds4_descriptor, sizeof(ds4_descriptor));
        xbox_hid->setBatteryLevel(100);
        xbox_input = xbox_hid->inputReport(1);
        BLECharacteristic output = xbox_hid->outputReport(5);
        hid_require_encryption(output, BLEPermission::ReadWriteEncrypted);
        for (auto &f : feature_sizes) {
            uint8_t data[64];
            uint16_t size = DS4Device::feature_report(f.id, data);
            BLECharacteristic feature = xbox_hid->featureReport(f.id);
            feature.setValue(data, size);
            hid_require_encryption(feature, BLEPermission::ReadWriteEncrypted);
        }
    } else {
        xbox_hid->manufacturer("Microsoft");
        xbox_hid->pnp(0x02, XBOX_VENDOR_ID, XBOX_PRODUCT_ID, XBOX_VERSION);
        xbox_hid->hidInfo(0x00, 0x01);
        xbox_hid->reportMap(xbox_descriptor, sizeof(xbox_descriptor));
        xbox_hid->setBatteryLevel(100);
        xbox_input = xbox_hid->inputReport(1);
        BLECharacteristic output = xbox_hid->outputReport(3);
        hid_require_encryption(output, BLEPermission::ReadWriteEncrypted);
    }
    hid_require_encryption(xbox_input, BLEPermission::ReadEncrypted);
    server.start();

    BLEAdvertising adv = BLE.getAdvertising();
    adv.setAppearance(BLE_APPEARANCE_HID_GAMEPAD);
    adv.setScanResponse(true);
    adv.start();
    ble_started = true;
    Serial.printf("bluetooth: \"%s\" (%s) visible\n", cfg.bt_name,
                  cfg.bt_profile == BT_PS5 ? "PS5 controller, experimental"
                  : cfg.bt_profile == BT_PS4 ? "PS4 controller, experimental" : "Xbox Wireless Controller");
}

/* true when a report was sent */
static bool ble_send(const Controls &c, uint32_t now)
{
    if (!ble_started || ble_clients <= 0) return false;
    if (cfg.bt_profile == BT_PS4 || cfg.bt_profile == BT_PS5) {
        /* DS4 / DualSense input report 0x01 (63 bytes: needs a large ATT MTU,
         * as Apple hosts use) */
        static uint8_t counter;
        uint8_t r[63];
        uint8_t key[11];
        if (cfg.bt_profile == BT_PS5) {
            build_ds5_report(r, c, counter, micros() * 3);   /* 0.33 us units */
            memcpy(key, r, sizeof(key));
            key[6] = 0;                    /* without the report counter */
        } else {
            build_ds4_report(r, c);
            memcpy(key, r, sizeof(key));
            key[6] &= 0x03;
            key[9] = key[10] = 0;          /* without the counter and the timestamp */
        }
        if (!memcmp(key, ps4_last, sizeof(key)) && now - xbox_last_ms < 100) return false;
        if (now - xbox_last_ms < 7) return false;
        memcpy(ps4_last, key, sizeof(key));
        xbox_last_ms = now;
        counter++;
        xbox_input.setValue(r, sizeof(r));
        if (!xbox_input.notify()) return false;
        ble_reports_sent++;
        return true;
    }
    uint8_t r[XBOX_REPORT_LEN];
    build_xbox_report(r, c);
    /* on change, and every 100 ms */
    if (!memcmp(r, xbox_last, sizeof(r)) && now - xbox_last_ms < 100) return false;
    if (now - xbox_last_ms < 7) return false;    /* about one per connection event */
    memcpy(xbox_last, r, sizeof(r));
    xbox_last_ms = now;
    xbox_input.setValue(r, sizeof(r));
    if (!xbox_input.notify()) return false;
    ble_reports_sent++;
    return true;
}

/* ------------------------------------------------------------------ */
/* network                                                             */
/* ------------------------------------------------------------------ */

static void send_text(const IPAddress &ip, uint16_t port, const char *text)
{
    data_udp.beginPacket(ip, port);
    data_udp.write((const uint8_t *) text, strlen(text));
    data_udp.endPacket();
}

static void handle_discovery()
{
    int size;
    while ((size = discovery_udp.parsePacket()) > 0) {
        char buf[64];
        int n = discovery_udp.read((uint8_t *) buf, sizeof(buf) - 1);
        if (n <= 0) continue;
        buf[n] = 0;
        if (strncmp(buf, "AVPAD? ", 7)) continue;
        char reply[96];
        snprintf(reply, sizeof(reply), "AVPAD! 2 %d %d %s\n", PAD_DATA_PORT, paired ? 1 : 0, cfg.name);
        /* answer from the data socket: the Vita then knows where to send */
        send_text(discovery_udp.remoteIP(), discovery_udp.remotePort(), reply);
        Serial.printf("discovery from %s\n", discovery_udp.remoteIP().toString().c_str());
    }
}

/* "AVKEY 2 <32 hex>": a Vita gives its key to a board not paired yet */
static void handle_key(const char *text, int n)
{
    uint8_t key[AVSEC_KEY_LEN];
    if (n < 8 + AVSEC_KEY_LEN * 2 || strncmp(text, "AVKEY 2 ", 8) || avsec_unhex(text + 8, key, sizeof(key))) {
        packets_rejected++;
        return;
    }
    if (paired) {
        if (!avsec_equal(key, paired_key, sizeof(key)))
            send_text(data_udp.remoteIP(), data_udp.remotePort(), "AVPAD- 2 other-vita\n");
        return;
    }
    memcpy(paired_key, key, sizeof(key));
    avsec_id(paired_key, paired_id);
    memset(&replay, 0, sizeof(replay));
    prefs.putBytes("token", paired_key, sizeof(paired_key));
    paired = true;
    Serial.printf("paired with the Vita at %s\n", data_udp.remoteIP().toString().c_str());
}

static void handle_data()
{
    int size;
    while ((size = data_udp.parsePacket()) > 0) {
        uint8_t buf[80];
        int n = data_udp.read(buf, sizeof(buf) - 1);
        if (n <= 0) continue;
        buf[n] = 0;
        if (n >= 8 && !memcmp(buf, "AVKEY ", 6)) {
            handle_key((const char *) buf, n);
            continue;
        }
        pad_packet_t p;
        if (n != (int) sizeof(p) || memcmp(buf, "AVP2", 4)) {
            packets_rejected++;
            continue;
        }
        memcpy(&p, buf, sizeof(p));
        if (!paired || !avsec_equal(p.id, paired_id, sizeof(paired_id)) || !avsec_packet_check(paired_key, buf)) {
            packets_rejected++;
            uint32_t now = millis();
            if (paired && now - last_rejected_status_ms > 1000) {
                last_rejected_status_ms = now;
                send_text(data_udp.remoteIP(), data_udp.remotePort(), "AVPAD- 2 other-vita\n");
            }
            continue;
        }
        /* a replayed or late packet (or the second copy of a change) is dropped */
        if (!avsec_replay_accept(&replay, p.session, p.seq)) continue;
        uint32_t now = millis();
        if (have_state && now - last_packet_ms > window_gap) window_gap = now - last_packet_ms;
        if (have_state && now - last_packet_ms > 100) {
            uint32_t gap = now - last_packet_ms;
            gaps++;
            if (gap > max_gap_ms) max_gap_ms = gap;
            if (gap >= PAD_FAILSAFE_MS) Serial.printf("no packet for %u ms: buttons were released\n", (unsigned) gap);
        }
        state = p;
        have_state = true;
        {
            Controls c;
            read_controls(c, !(p.flags & 1));
            uint32_t m = controls_mask(c);
            presses_in += __builtin_popcount(m & ~mask_in_prev);
            held_mask |= m & ~mask_in_prev;
            mask_in_prev = m;
        }
        last_packet_ms = now;
        vita_ip = data_udp.remoteIP();
        vita_port = data_udp.remotePort();
        packets_ok++;
    }
}

/* ------------------------------------------------------------------ */
/* status LED (RGB LED of the DevKit boards, if any)                   */
/* ------------------------------------------------------------------ */

#ifndef PAD_LED_PIN
#ifdef RGB_BUILTIN
#define PAD_LED_PIN RGB_BUILTIN
#endif
#endif
#ifndef PAD_LED_PIN2
#define PAD_LED_PIN2 38
#endif
#ifndef PAD_LED_PIN3
#define PAD_LED_PIN3 21
#endif

static void led_write(int pin, uint8_t r, uint8_t g, uint8_t b)
{
#if ESP_ARDUINO_VERSION_MAJOR >= 3
    rgbLedWrite(pin, r, g, b);
#else
    neopixelWrite(pin, r, g, b);
#endif
}

static void led(uint8_t r, uint8_t g, uint8_t b)
{
    static uint32_t last = 0xFFFFFFFF;
    uint32_t c = ((uint32_t) r << 16) | ((uint32_t) g << 8) | b;
    if (c == last) return;
    last = c;
#ifdef PAD_LED_PIN
    led_write(PAD_LED_PIN, r, g, b);
#endif
#if PAD_LED_PIN2 >= 0
    led_write(PAD_LED_PIN2, r, g, b);
#endif
#if PAD_LED_PIN3 >= 0
    led_write(PAD_LED_PIN3, r, g, b);
#endif
}

/* ------------------------------------------------------------------ */

void setup()
{
    Serial.begin(115200);   /* UART port of the board, for diagnostics */
    load_settings();

    uint64_t chip = ESP.getEfuseMac();
    for (int i = 0; i < 6; i++) controller_mac[i] = (uint8_t) (chip >> (8 * i));

    prefs.begin("vitaicontrol", false);
    paired = prefs.getBytes("token", paired_key, sizeof(paired_key)) == sizeof(paired_key);
    if (paired) avsec_id(paired_key, paired_id);

    /* wired: a DualShock 4 (CUH-ZCT2) as seen by the Mac, iPad or iPhone */
    USB.VID(0x054C);
    USB.PID(0x09CC);
    USB.firmwareVersion(0x0100);
    USB.manufacturerName("Sony Interactive Entertainment");
    USB.productName("Wireless Controller");
    HID.begin();
    USB.begin();

    pinMode(PAD_RESET_PIN, INPUT_PULLUP);

    /* wireless: Xbox controller over Bluetooth LE, started in loop() only if
     * no USB host shows up: never two controllers for the same buttons */
    ble_wanted = cfg.bt_enabled;

    wifi_start();
    data_udp.begin(PAD_DATA_PORT);
    discovery_udp.begin(PAD_DISCOVERY_PORT);

    Serial.printf("VitaIControl %s (ESP32-S3): %s, Wi-Fi %s \"%s\" (%s), bluetooth %s, paired=%d\n",
                  FIRMWARE_VERSION, cfg.name, cfg.wifi_mode == VIC_WIFI_AP ? "access point" : "network",
                  cfg.wifi_mode == VIC_WIFI_AP ? cfg.ap_ssid : cfg.sta_ssid,
                  cfg.from_installer ? "installer" : "default", cfg.bt_enabled ? "on" : "off", paired);
}

void loop()
{
    static wl_status_t last_wifi = WL_IDLE_STATUS;
    static uint32_t reset_pressed_ms, last_log_ms;
    uint32_t now = millis();

    wl_status_t wifi = WiFi.status();
    if (cfg.wifi_mode == VIC_WIFI_JOIN) {
        /* small boards (ESP32-S3-Zero, Super Mini...) often cannot finish the
         * connection at full transmit power (it also looks like a password
         * error): every 20 s without Wi-Fi, switch between reduced and full power */
        if (wifi != WL_CONNECTED && now - wifi_started_ms > 20000) {
            wifi_low_power = !wifi_low_power;
            wifi_started_ms = now;
            Serial.printf("Wi-Fi not connected (reason %u): retrying at %s power\n", (unsigned) wifi_reason,
                          wifi_low_power ? "reduced" : "full");
            WiFi.disconnect();
            WiFi.setTxPower(wifi_low_power ? WIFI_POWER_8_5dBm : WIFI_POWER_19_5dBm);
            wifi_connect();
        }
        if (wifi != last_wifi) {
            last_wifi = wifi;
            if (wifi == WL_CONNECTED)
                Serial.printf("Wi-Fi connected, IP %s\n", WiFi.localIP().toString().c_str());
            else
                Serial.printf("Wi-Fi status %d\n", (int) wifi);
        }
    }

    bool net = wifi_ready();
    if (net) {
        handle_discovery();
        handle_data();
    }
    /* read the time again: a packet received just now has last_packet_ms
     * later than the "now" of the top of the loop, and the unsigned
     * difference would wrap around: the buttons would be released for one
     * report, then pressed again (repeated presses on the host) */
    now = millis();

    bool alive = have_state && (int32_t) (now - last_packet_ms) < PAD_FAILSAFE_MS && (state.flags & 1);
    Controls controls;
    read_controls(controls, !alive);
    if (alive) apply_mask(controls, held_mask);
    else held_mask = 0;
    bool delivered = false;   /* a report carrying these controls reached a host */

    /* a USB host has configured the wired controller (HID.ready() is not
     * that: it is false while each report is being sent) */
    bool usb_host = (bool) USB;

    /* USB: a DS4 reports every 4 ms */
    uint32_t us = micros();
    if (us - last_report_us >= 4000 && HID.ready()) {
        uint8_t report[63];
        sensor_timestamp += (uint16_t) ((us - last_report_us) * 3 / 16);  /* 5.33 us units */
        last_report_us = us;
        build_ds4_report(report, controls);
        if (HID.SendReport(0x01, report, sizeof(report), 4)) {
            reports_sent++;
            if (usb_host) delivered = true;
            uint32_t m = controls_mask(controls);
            presses_out += __builtin_popcount(m & ~mask_out_prev);
            mask_out_prev = m;
            report_counter = (report_counter + 1) & 0x3F;
        }
    }

    /* Bluetooth LE: only when no USB host sees the wired controller (a host
     * with both would get every button twice); Wi-Fi power saving is
     * required once Bluetooth shares the radio */
    if (ble_wanted && !ble_started && now > BLE_START_DELAY_MS && !usb_host) {
        ble_wanted = false;
        WiFi.setSleep(WIFI_PS_MIN_MODEM);
        ble_start();
    }
    if (ble_started) {
        if (usb_host) {
            Controls released;
            read_controls(released, true);
            ble_send(released, now);
        } else if (ble_send(controls, now)) {
            delivered = true;
        }
    }

    bool host = usb_host || ble_clients > 0;
    if (delivered || !host) held_mask = 0;

    /* tell the Vita how things are, once a second ("usb" = a host sees the controller) */
    if (have_state && now - last_status_ms >= 1000 && net) {
        last_status_ms = now;
        if (now - window_start_ms >= 5000) {
            prev_window_gap = window_gap;
            window_gap = 0;
            window_start_ms = now;
        }
        char text[112];
        snprintf(text, sizeof(text), "AVPAD+ 2 usb=%d paired=%d gap=%u in=%u out=%u\n", host ? 1 : 0, paired ? 1 : 0,
                 (unsigned) (window_gap > prev_window_gap ? window_gap : prev_window_gap),
                 (unsigned) presses_in, (unsigned) presses_out);
        send_text(vita_ip, vita_port, text);
    }

    /* status line for the installer's "board log" (UART port, 115200 bauds) */
    if (now - last_log_ms >= 3000) {
        last_log_ms = now;
        const char *w;
        if (cfg.wifi_mode == VIC_WIFI_AP) {
            w = "point d'accès";
        } else {
            static const char *const names[] = { "attente", "réseau introuvable", "recherche terminée", "connecté",
                                                 "mot de passe refusé ou connexion échouée", "connexion perdue",
                                                 "déconnecté" };
            w = wifi == WL_NO_SHIELD ? "pas de Wi-Fi" : (int) wifi >= 0 && (int) wifi <= 6 ? names[wifi] : "?";
            if (wifi != WL_CONNECTED) {
                int kind = wifi_fail_kind();
                if (kind == WIFI_FAIL_NOT_FOUND) w = "réseau introuvable (nom, 5 GHz seulement, ou trop loin)";
                else if (kind == WIFI_FAIL_PASSWORD) w = "mot de passe refusé";
            }
        }
        String ip = cfg.wifi_mode == VIC_WIFI_AP ? WiFi.softAPIP().toString()
                  : wifi == WL_CONNECTED ? WiFi.localIP().toString() : String("-");
        Serial.printf("AVPAD-STATUS chip=esp32s3 fw=%s mode=%s wifi=\"%s\" (%s) ssid=\"%s\" ip=%s rssi=%d "
                      "clients=%d usb=%d bt=%s btclients=%d vita=%d paired=%d packets=%u rejected=%u "
                      "gaps=%u maxgap=%u name=\"%s\"\n",
                      FIRMWARE_VERSION, cfg.wifi_mode == VIC_WIFI_AP ? "ap" : "join", w,
                      cfg.from_installer ? "installer" : "default",
                      cfg.wifi_mode == VIC_WIFI_AP ? cfg.ap_ssid : cfg.sta_ssid, ip.c_str(),
                      cfg.wifi_mode == VIC_WIFI_JOIN && wifi == WL_CONNECTED ? (int) WiFi.RSSI() : 0,
                      cfg.wifi_mode == VIC_WIFI_AP ? (int) WiFi.softAPgetStationNum() : 0,
                      usb_host ? 1 : 0, ble_started ? (cfg.bt_profile == BT_PS5 ? "ps5-le" : cfg.bt_profile == BT_PS4 ? "ps4-le" : "xbox-le") : ble_wanted ? "waiting" : "off", (int) ble_clients,
                      alive ? 1 : 0, paired ? 1 : 0, (unsigned) packets_ok, (unsigned) packets_rejected,
                      (unsigned) gaps, (unsigned) max_gap_ms, cfg.name);
    }

    /* BOOT held: 3 s forget the paired Vita, 10 s also the Bluetooth devices */
    if (digitalRead(PAD_RESET_PIN) == LOW) {
        if (!reset_pressed_ms) reset_pressed_ms = now ? now : 1;
        uint32_t held = now - reset_pressed_ms;
        if (held > 3000 && paired) {
            prefs.remove("token");
            paired = false;
            have_state = false;
            memset(&replay, 0, sizeof(replay));
            Serial.println("paired Vita forgotten");
        }
        if (held > 10000) {
            if (ble_started) BLE.getSecurity().deleteAllBonds();
            Serial.println("Bluetooth devices forgotten, restarting");
            led(48, 48, 48);
            delay(500);
            ESP.restart();
        }
    } else {
        reset_pressed_ms = 0;
    }

    /* red: no Wi-Fi (slow blink: network not found, fast blink: password
     * refused), orange: access point without the Vita, purple: no host
     * (neither USB nor Bluetooth), blue: waiting for the Vita, green: playing */
    if (!net) {
        int kind = wifi_fail_kind();
        bool on = kind == WIFI_FAIL_NOT_FOUND ? (now / 500) % 2 == 0
                : kind == WIFI_FAIL_PASSWORD  ? (now / 125) % 2 == 0
                : true;
        if (on) led(48, 0, 0);
        else led(0, 0, 0);
    }
    else if (cfg.wifi_mode == VIC_WIFI_AP && WiFi.softAPgetStationNum() == 0 && !alive) led(48, 20, 0);
    else if (!host) led(36, 0, 36);
    else if (alive) led(0, 48, 0);
    else led(0, 0, 48);

    delay(1);
}
