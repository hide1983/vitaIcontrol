/*
 * VitaIControl - classic ESP32 firmware (ESP-IDF)
 *
 * Turns a PS Vita into a WIRELESS PS4 controller for a Mac, an iPad or an
 * iPhone. The Vita (AirVita "pad=wifi", or the airvita_remote_pad plugin)
 * sends its buttons over Wi-Fi; the board passes them on over classic
 * Bluetooth as a DualShock 4 (ds4_bt.c).
 *
 *   Vita --Wi-Fi (UDP 47820)--> ESP32 --Bluetooth--> "Wireless Controller"
 *
 * The classic ESP32 has no native USB: for a WIRED controller use an
 * ESP32-S3 and firmware/vitaicontrol_s3.
 *
 * Wi-Fi: either the board joins an existing network (the Vita's), or it
 * creates its own access point and the Vita connects to it. The settings
 * are written by the VitaIControl installer in the "vicfg" sector
 * (partitions.csv, 0x290000, same layout as the ESP32-S3 firmware).
 *
 * Network protocol: AirVita's version 2, signed packets (avsec.h; details in
 * the ESP32-S3 firmware). The first Vita key received is remembered.
 *   BOOT held 3 s : forget the Vita
 *   BOOT held 10 s: forget the Vita and the Bluetooth hosts, restart
 *
 * Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.
 */
#include <stdio.h>
#include <string.h>
#include <inttypes.h>

#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "esp_system.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_timer.h"
#include "esp_event.h"
#include "esp_netif.h"
#include "esp_wifi.h"
#include "esp_partition.h"
#include "esp_flash.h"
#include "nvs_flash.h"
#include "avsec.h"   /* AirVita's signed packets (protocol 2) */
#include "nvs.h"
#include "driver/gpio.h"
#include "lwip/sockets.h"
#include "lwip/inet.h"

#include "config.h"
#include "controls.h"
#include "ds4_bt.h"

static const char *TAG = "vitaicontrol";

static uint32_t now_ms(void) { return (uint32_t) (esp_timer_get_time() / 1000); }

/* ------------------------------------------------------------------ */
/* settings ("vicfg" sector, see the ESP32-S3 firmware for the layout) */
/* ------------------------------------------------------------------ */

#define VICFG_SUBTYPE 0x99
#define VICFG_OFFSET  0x290000
#define VICFG_SIZE    512

enum { VIC_WIFI_JOIN = 0, VIC_WIFI_AP = 1 };

static struct {
    uint8_t wifi_mode;
    uint8_t ap_channel;
    bool bt_enabled;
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

static void copy_field(char *dst, size_t size, const uint8_t *src)
{
    memcpy(dst, src, size - 1);
    dst[size - 1] = 0;
}

static void load_settings(void)
{
    uint8_t mac[6];
    esp_read_mac(mac, ESP_MAC_WIFI_STA);
    cfg.wifi_mode = VIC_WIFI_AP;
    cfg.ap_channel = DEFAULT_AP_CHANNEL;
    cfg.bt_enabled = DEFAULT_BT_ENABLED;
    snprintf(cfg.ap_ssid, sizeof(cfg.ap_ssid), "VitaIControl-%02X%02X", mac[4], mac[5]);
    snprintf(cfg.ap_pass, sizeof(cfg.ap_pass), "%s", DEFAULT_AP_PASSWORD);
    snprintf(cfg.name, sizeof(cfg.name), "%s", DEFAULT_NAME);
    snprintf(cfg.bt_name, sizeof(cfg.bt_name), "%s", DEFAULT_BT_NAME);

    static uint8_t b[VICFG_SIZE];
    const esp_partition_t *part = esp_partition_find_first(ESP_PARTITION_TYPE_DATA,
                                                           (esp_partition_subtype_t) VICFG_SUBTYPE, "vicfg");
    esp_err_t err = part ? esp_partition_read(part, 0, b, sizeof(b))
                         : esp_flash_read(NULL, b, VICFG_OFFSET, sizeof(b));
    if (err != ESP_OK) return;
    if (memcmp(b, "VICFG01", 8) != 0) {
        ESP_LOGI(TAG, "no settings from the installer: default access point");
        return;
    }
    uint32_t crc = (uint32_t) b[508] | (uint32_t) b[509] << 8 | (uint32_t) b[510] << 16 | (uint32_t) b[511] << 24;
    if (crc != crc32_calc(b, 508)) {
        ESP_LOGW(TAG, "settings damaged (CRC): default access point");
        return;
    }
    cfg.wifi_mode = b[8] == VIC_WIFI_JOIN ? VIC_WIFI_JOIN : VIC_WIFI_AP;
    if (b[9] >= 1 && b[9] <= 13) cfg.ap_channel = b[9];
    cfg.bt_enabled = b[10] != 0;
    copy_field(cfg.sta_ssid, sizeof(cfg.sta_ssid), b + 12);
    copy_field(cfg.sta_pass, sizeof(cfg.sta_pass), b + 45);
    if (b[110]) copy_field(cfg.ap_ssid, sizeof(cfg.ap_ssid), b + 110);
    copy_field(cfg.ap_pass, sizeof(cfg.ap_pass), b + 143);
    if (b[208]) copy_field(cfg.name, sizeof(cfg.name), b + 208);
    if (b[240]) copy_field(cfg.bt_name, sizeof(cfg.bt_name), b + 240);
    size_t ap_len = strlen(cfg.ap_pass);
    if (ap_len > 0 && ap_len < 8) cfg.ap_pass[0] = 0;
    if (cfg.wifi_mode == VIC_WIFI_JOIN && !cfg.sta_ssid[0]) cfg.wifi_mode = VIC_WIFI_AP;
    cfg.from_installer = true;
}

/* ------------------------------------------------------------------ */
/* Wi-Fi                                                               */
/* ------------------------------------------------------------------ */

static volatile bool sta_has_ip;
static volatile uint16_t wifi_reason;
static esp_ip4_addr_t own_ip;

enum { WIFI_FAIL_NONE, WIFI_FAIL_NOT_FOUND, WIFI_FAIL_PASSWORD, WIFI_FAIL_OTHER };

static int wifi_fail_kind(void)
{
    switch (wifi_reason) {
    case 0: return WIFI_FAIL_NONE;
    case 201: case 210: case 211: case 212: return WIFI_FAIL_NOT_FOUND;
    case 14: case 15: case 202: case 204: return WIFI_FAIL_PASSWORD;
    default: return WIFI_FAIL_OTHER;
    }
}

static void wifi_event(void *arg, esp_event_base_t base, int32_t id, void *data)
{
    (void) arg;
    if (base == WIFI_EVENT && id == WIFI_EVENT_STA_START) {
        esp_wifi_connect();
    } else if (base == WIFI_EVENT && id == WIFI_EVENT_STA_DISCONNECTED) {
        wifi_event_sta_disconnected_t *d = (wifi_event_sta_disconnected_t *) data;
        wifi_reason = d->reason;
        sta_has_ip = false;
        esp_wifi_connect();
    } else if (base == IP_EVENT && id == IP_EVENT_STA_GOT_IP) {
        ip_event_got_ip_t *e = (ip_event_got_ip_t *) data;
        own_ip = e->ip_info.ip;
        wifi_reason = 0;
        sta_has_ip = true;
        ESP_LOGI(TAG, "Wi-Fi connected, IP " IPSTR, IP2STR(&own_ip));
    } else if (base == WIFI_EVENT && id == WIFI_EVENT_AP_STACONNECTED) {
        ESP_LOGI(TAG, "a device joined the access point");
    }
}

static void wifi_start(void)
{
    ESP_ERROR_CHECK(esp_netif_init());
    ESP_ERROR_CHECK(esp_event_loop_create_default());
    esp_netif_t *netif = cfg.wifi_mode == VIC_WIFI_AP ? esp_netif_create_default_wifi_ap()
                                                       : esp_netif_create_default_wifi_sta();
    esp_netif_set_hostname(netif, "vitaicontrol");

    wifi_init_config_t init = WIFI_INIT_CONFIG_DEFAULT();
    ESP_ERROR_CHECK(esp_wifi_init(&init));
    esp_wifi_set_storage(WIFI_STORAGE_RAM);
    esp_event_handler_register(WIFI_EVENT, ESP_EVENT_ANY_ID, wifi_event, NULL);
    esp_event_handler_register(IP_EVENT, IP_EVENT_STA_GOT_IP, wifi_event, NULL);

    wifi_config_t c;
    memset(&c, 0, sizeof(c));
    if (cfg.wifi_mode == VIC_WIFI_AP) {
        memcpy(c.ap.ssid, cfg.ap_ssid, strlen(cfg.ap_ssid));
        c.ap.ssid_len = (uint8_t) strlen(cfg.ap_ssid);
        memcpy(c.ap.password, cfg.ap_pass, strlen(cfg.ap_pass));
        c.ap.channel = cfg.ap_channel;
        c.ap.max_connection = 4;
        c.ap.authmode = cfg.ap_pass[0] ? WIFI_AUTH_WPA2_PSK : WIFI_AUTH_OPEN;
        c.ap.pmf_cfg.required = false;
        ESP_ERROR_CHECK(esp_wifi_set_mode(WIFI_MODE_AP));
        ESP_ERROR_CHECK(esp_wifi_set_config(WIFI_IF_AP, &c));
        esp_netif_ip_info_t info;
        if (esp_netif_get_ip_info(netif, &info) == ESP_OK) own_ip = info.ip;
    } else {
        memcpy(c.sta.ssid, cfg.sta_ssid, strlen(cfg.sta_ssid));
        memcpy(c.sta.password, cfg.sta_pass, strlen(cfg.sta_pass));
        /* accept what recent boxes ask for (WPA3 hash-to-element, PMF) and old WPA too */
        c.sta.threshold.authmode = cfg.sta_pass[0] ? WIFI_AUTH_WPA_PSK : WIFI_AUTH_OPEN;
        c.sta.sae_pwe_h2e = WPA3_SAE_PWE_BOTH;
        c.sta.pmf_cfg.required = false;
        ESP_ERROR_CHECK(esp_wifi_set_mode(WIFI_MODE_STA));
        ESP_ERROR_CHECK(esp_wifi_set_config(WIFI_IF_STA, &c));
    }
    ESP_ERROR_CHECK(esp_wifi_start());
    /* power saving delays packets, but it is required when Bluetooth shares the radio */
    esp_wifi_set_ps(cfg.bt_enabled ? WIFI_PS_MIN_MODEM : WIFI_PS_NONE);
    if (cfg.wifi_mode == VIC_WIFI_AP)
        ESP_LOGI(TAG, "access point \"%s\" (%s), channel %u, address " IPSTR, cfg.ap_ssid,
                 cfg.ap_pass[0] ? "WPA2" : "open", (unsigned) cfg.ap_channel, IP2STR(&own_ip));
}

static bool wifi_ready(void) { return cfg.wifi_mode == VIC_WIFI_AP || sta_has_ip; }

static int ap_clients(void)
{
    if (cfg.wifi_mode != VIC_WIFI_AP) return 0;
    wifi_sta_list_t list;
    return esp_wifi_ap_get_sta_list(&list) == ESP_OK ? list.num : 0;
}

/* ------------------------------------------------------------------ */
/* the Vita                                                            */
/* ------------------------------------------------------------------ */

/* "AVP2": buttons (SceCtrl), sticks, touch, flags (bit 0: the sender is in the foreground), signed */
typedef avsec_pad_packet_t pad_packet_t;

enum {
    VITA_SELECT = 0x0001, VITA_L3 = 0x0002, VITA_R3 = 0x0004, VITA_START = 0x0008,
    VITA_UP = 0x0010, VITA_RIGHT = 0x0020, VITA_DOWN = 0x0040, VITA_LEFT = 0x0080,
    VITA_L = 0x0100, VITA_R = 0x0200, VITA_L1 = 0x0400, VITA_R1 = 0x0800,
    VITA_TRIANGLE = 0x1000, VITA_CIRCLE = 0x2000, VITA_CROSS = 0x4000, VITA_SQUARE = 0x8000,
};
enum {
    TOUCH_ZL = 1 << 0, TOUCH_L3 = 1 << 1, TOUCH_HOME = 1 << 2, TOUCH_CAPTURE = 1 << 3,
    TOUCH_R3 = 1 << 4, TOUCH_ZR = 1 << 5, TOUCH_SWAP_LEFT = 1 << 6, TOUCH_SWAP_RIGHT = 1 << 7,
};

static int data_sock = -1, discovery_sock = -1;
static pad_packet_t state;
static bool have_state;
static uint32_t last_packet_ms;
static uint8_t paired_key[AVSEC_KEY_LEN];   /* the paired Vita's key */
static uint8_t paired_id[AVSEC_ID_LEN];
static avsec_replay_t replay;
static bool paired;
static nvs_handle_t prefs;
static struct sockaddr_in vita_addr;
static uint32_t packets_ok, packets_rejected, gaps, max_gap_ms, last_rejected_status_ms;
static uint32_t window_gap, prev_window_gap, window_start_ms;   /* longest wait, per 5 s window */

/* one bit per control, to count presses (diagnosis shown by the Vita app) */
static uint32_t controls_mask(const controls_t *c)
{
    const bool bits[] = { c->up, c->down, c->left, c->right, c->cross, c->circle, c->square, c->triangle,
                          c->l1, c->r1, c->l2, c->r2, c->l3, c->r3, c->select, c->start, c->home, c->capture };
    uint32_t m = 0;
    for (unsigned i = 0; i < sizeof(bits) / sizeof(bits[0]); i++)
        if (bits[i]) m |= 1u << i;
    return m;
}

static uint32_t presses_in, presses_out, mask_in_prev, mask_out_prev;
static void read_controls(controls_t *c, bool neutral);

static int open_udp(uint16_t port)
{
    int s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (s < 0) return -1;
    int one = 1;
    setsockopt(s, SOL_SOCKET, SO_BROADCAST, &one, sizeof(one));
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    struct sockaddr_in a = { 0 };
    a.sin_family = AF_INET;
    a.sin_port = htons(port);
    a.sin_addr.s_addr = htonl(INADDR_ANY);
    if (bind(s, (struct sockaddr *) &a, sizeof(a)) < 0) {
        close(s);
        return -1;
    }
    fcntl(s, F_SETFL, O_NONBLOCK);
    return s;
}

static void send_text(const struct sockaddr_in *to, const char *text)
{
    sendto(data_sock, text, strlen(text), 0, (const struct sockaddr *) to, sizeof(*to));
}

static void handle_discovery(void)
{
    char buf[64];
    struct sockaddr_in from;
    socklen_t len = sizeof(from);
    int n;
    while ((n = recvfrom(discovery_sock, buf, sizeof(buf) - 1, 0, (struct sockaddr *) &from, &len)) > 0) {
        buf[n] = 0;
        len = sizeof(from);
        if (strncmp(buf, "AVPAD? ", 7)) continue;
        char reply[96];
        snprintf(reply, sizeof(reply), "AVPAD! 2 %d %d %s\n", PAD_DATA_PORT, paired ? 1 : 0, cfg.name);
        send_text(&from, reply);   /* from the data socket: the Vita then knows where to send */
        ESP_LOGI(TAG, "discovery from %s", inet_ntoa(from.sin_addr));
    }
}

/* "AVKEY 2 <32 hex>": a Vita gives its key to a board not paired yet */
static void handle_key(const char *text, int n, const struct sockaddr_in *from)
{
    uint8_t key[AVSEC_KEY_LEN];
    if (n < 8 + AVSEC_KEY_LEN * 2 || strncmp(text, "AVKEY 2 ", 8) || avsec_unhex(text + 8, key, sizeof(key))) {
        packets_rejected++;
        return;
    }
    if (paired) {
        if (!avsec_equal(key, paired_key, sizeof(key))) send_text(from, "AVPAD- 2 other-vita\n");
        return;
    }
    memcpy(paired_key, key, sizeof(key));
    avsec_id(paired_key, paired_id);
    memset(&replay, 0, sizeof(replay));
    nvs_set_blob(prefs, "token", paired_key, sizeof(paired_key));
    nvs_commit(prefs);
    paired = true;
    ESP_LOGI(TAG, "paired with the Vita at %s", inet_ntoa(from->sin_addr));
}

static void handle_data(void)
{
    uint8_t buf[80];
    struct sockaddr_in from;
    socklen_t len = sizeof(from);
    int n;
    while ((n = recvfrom(data_sock, buf, sizeof(buf) - 1, 0, (struct sockaddr *) &from, &len)) > 0) {
        len = sizeof(from);
        buf[n] = 0;
        if (n >= 8 && !memcmp(buf, "AVKEY ", 6)) {
            handle_key((const char *) buf, n, &from);
            continue;
        }
        pad_packet_t p;
        if (n != (int) sizeof(p) || memcmp(buf, "AVP2", 4)) {
            packets_rejected++;
            continue;
        }
        memcpy(&p, buf, sizeof(p));
        uint32_t now = now_ms();
        if (!paired || !avsec_equal(p.id, paired_id, sizeof(paired_id)) || !avsec_packet_check(paired_key, buf)) {
            packets_rejected++;
            if (paired && now - last_rejected_status_ms > 1000) {
                last_rejected_status_ms = now;
                send_text(&from, "AVPAD- 2 other-vita\n");
            }
            continue;
        }
        /* a replayed or late packet (or the second copy of a change) is dropped */
        if (!avsec_replay_accept(&replay, p.session, p.seq)) continue;
        if (have_state && now - last_packet_ms > window_gap) window_gap = now - last_packet_ms;
        if (have_state && now - last_packet_ms > 100) {
            uint32_t gap = now - last_packet_ms;
            gaps++;
            if (gap > max_gap_ms) max_gap_ms = gap;
        }
        state = p;
        have_state = true;
        {
            controls_t c;
            read_controls(&c, !(p.flags & 1));
            uint32_t m = controls_mask(&c);
            presses_in += __builtin_popcount(m & ~mask_in_prev);
            mask_in_prev = m;
        }
        last_packet_ms = now;
        vita_addr = from;
        packets_ok++;
    }
}

static void read_controls(controls_t *c, bool neutral)
{
    memset(c, 0, sizeof(*c));
    c->lx = c->ly = c->rx = c->ry = 128;
    if (neutral) return;
    uint32_t b = state.buttons;
    uint8_t t = state.touch;
    c->lx = state.lx; c->ly = state.ly; c->rx = state.rx; c->ry = state.ry;
    c->up = b & VITA_UP; c->down = b & VITA_DOWN; c->left = b & VITA_LEFT; c->right = b & VITA_RIGHT;
    c->cross = b & VITA_CROSS; c->circle = b & VITA_CIRCLE; c->square = b & VITA_SQUARE; c->triangle = b & VITA_TRIANGLE;
    c->l1 = b & (VITA_L | VITA_L1); c->l2 = t & TOUCH_ZL;
    c->r1 = b & (VITA_R | VITA_R1); c->r2 = t & TOUCH_ZR;
    if (t & TOUCH_SWAP_LEFT) { bool x = c->l1; c->l1 = c->l2; c->l2 = x; }
    if (t & TOUCH_SWAP_RIGHT) { bool x = c->r1; c->r1 = c->r2; c->r2 = x; }
    c->l3 = (b & VITA_L3) || (t & TOUCH_L3);
    c->r3 = (b & VITA_R3) || (t & TOUCH_R3);
    c->select = b & VITA_SELECT; c->start = b & VITA_START;
    c->home = t & TOUCH_HOME; c->capture = t & TOUCH_CAPTURE;
}

/* ------------------------------------------------------------------ */
/* LED                                                                 */
/* ------------------------------------------------------------------ */

static void led_set(bool on)
{
#if LED_GPIO >= 0
    static int last = -1;
    if (last == (int) on) return;
    last = on;
    gpio_set_level(LED_GPIO, on ? LED_ON_LEVEL : !LED_ON_LEVEL);
#else
    (void) on;
#endif
}

/* ------------------------------------------------------------------ */

void app_main(void)
{
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        nvs_flash_erase();
        err = nvs_flash_init();
    }
    ESP_ERROR_CHECK(err);

    load_settings();

    nvs_open("vitaicontrol", NVS_READWRITE, &prefs);
    size_t token_len = sizeof(paired_key);
    paired = nvs_get_blob(prefs, "token", paired_key, &token_len) == ESP_OK && token_len == sizeof(paired_key);
    if (paired) avsec_id(paired_key, paired_id);

#if LED_GPIO >= 0
    gpio_reset_pin(LED_GPIO);
    gpio_set_direction(LED_GPIO, GPIO_MODE_OUTPUT);
#endif
    gpio_reset_pin(PAD_RESET_GPIO);
    gpio_set_direction(PAD_RESET_GPIO, GPIO_MODE_INPUT);
    gpio_set_pull_mode(PAD_RESET_GPIO, GPIO_PULLUP_ONLY);

    if (cfg.bt_enabled) {
        err = ds4_bt_start(cfg.bt_name);
        if (err != ESP_OK) {
            ESP_LOGE(TAG, "Bluetooth start failed: %s", esp_err_to_name(err));
            cfg.bt_enabled = false;
        }
    }
    wifi_start();

    data_sock = open_udp(PAD_DATA_PORT);
    discovery_sock = open_udp(PAD_DISCOVERY_PORT);
    if (data_sock < 0 || discovery_sock < 0) ESP_LOGE(TAG, "UDP sockets failed");

    printf("VitaIControl %s (ESP32): %s, Wi-Fi %s \"%s\" (%s), bluetooth %s, paired=%d\n", FIRMWARE_VERSION,
           cfg.name, cfg.wifi_mode == VIC_WIFI_AP ? "access point" : "network",
           cfg.wifi_mode == VIC_WIFI_AP ? cfg.ap_ssid : cfg.sta_ssid,
           cfg.from_installer ? "installer" : "default", cfg.bt_enabled ? "on" : "off", paired);

    uint32_t last_report_ms = 0, last_status_ms = 0, last_log_ms = 0, last_poll_ms = 0, reset_pressed_ms = 0;
    for (;;) {
        uint32_t now = now_ms();
        bool net = wifi_ready();

        if (net && data_sock >= 0) {
            /* wait up to 2 ms for a packet */
            fd_set fds;
            FD_ZERO(&fds);
            FD_SET(data_sock, &fds);
            FD_SET(discovery_sock, &fds);
            struct timeval tv = { .tv_sec = 0, .tv_usec = 2000 };
            int maxfd = data_sock > discovery_sock ? data_sock : discovery_sock;
            if (select(maxfd + 1, &fds, NULL, NULL, &tv) > 0) {
                if (FD_ISSET(discovery_sock, &fds)) handle_discovery();
                if (FD_ISSET(data_sock, &fds)) handle_data();
            }
        } else {
            vTaskDelay(pdMS_TO_TICKS(5));
        }
        now = now_ms();

        bool alive = have_state && (int32_t) (now - last_packet_ms) < PAD_FAILSAFE_MS && (state.flags & 1);
        bool host = cfg.bt_enabled && ds4_bt_connected();

        /* Bluetooth: 100 reports a second */
        if (now - last_report_ms >= 10) {
            last_report_ms = now;
            controls_t c;
            read_controls(&c, !alive);
            if (cfg.bt_enabled && host) {
                ds4_bt_send(&c);
                uint32_t m = controls_mask(&c);
                presses_out += __builtin_popcount(m & ~mask_out_prev);
                mask_out_prev = m;
            }
        }
        if (cfg.bt_enabled && now - last_poll_ms >= 15000) {
            last_poll_ms = now;
            ds4_bt_poll();
        }

        /* tell the Vita how things are ("usb" = a host sees the controller) */
        if (have_state && net && now - last_status_ms >= 1000) {
            last_status_ms = now;
            if (now - window_start_ms >= 5000) {
                prev_window_gap = window_gap;
                window_gap = 0;
                window_start_ms = now;
            }
            char text[112];
            snprintf(text, sizeof(text), "AVPAD+ 2 usb=%d paired=%d gap=%" PRIu32 " in=%" PRIu32 " out=%" PRIu32 "\n",
                     host ? 1 : 0, paired ? 1 : 0, window_gap > prev_window_gap ? window_gap : prev_window_gap,
                     presses_in, presses_out);
            send_text(&vita_addr, text);
        }

        /* status line for the installer's "board log" (115200 bauds) */
        if (now - last_log_ms >= 3000) {
            last_log_ms = now;
            const char *w = "point d'accès";
            if (cfg.wifi_mode == VIC_WIFI_JOIN) {
                int kind = wifi_fail_kind();
                w = sta_has_ip ? "connecté"
                  : kind == WIFI_FAIL_NOT_FOUND ? "réseau introuvable (nom, 5 GHz seulement, ou trop loin)"
                  : kind == WIFI_FAIL_PASSWORD ? "mot de passe refusé"
                  : "connexion en cours";
            }
            char ip[16] = "-";
            if (net) snprintf(ip, sizeof(ip), IPSTR, IP2STR(&own_ip));
            int rssi = 0;
            if (cfg.wifi_mode == VIC_WIFI_JOIN && sta_has_ip) esp_wifi_sta_get_rssi(&rssi);
            printf("AVPAD-STATUS chip=esp32 fw=%s mode=%s wifi=\"%s\" (%s) ssid=\"%s\" ip=%s rssi=%d clients=%d "
                   "usb=0 bt=%s btclients=%d btfull=%d vita=%d paired=%d packets=%" PRIu32 " rejected=%" PRIu32
                   " gaps=%" PRIu32 " maxgap=%" PRIu32 " name=\"%s\"\n",
                   FIRMWARE_VERSION, cfg.wifi_mode == VIC_WIFI_AP ? "ap" : "join", w,
                   cfg.from_installer ? "installer" : "default",
                   cfg.wifi_mode == VIC_WIFI_AP ? cfg.ap_ssid : cfg.sta_ssid, ip, rssi, ap_clients(),
                   cfg.bt_enabled ? "ds4-bt" : "off", host ? 1 : 0, cfg.bt_enabled && ds4_bt_full_mode() ? 1 : 0,
                   alive ? 1 : 0, paired ? 1 : 0, packets_ok, packets_rejected, gaps, max_gap_ms, cfg.name);
        }

        /* BOOT held: 3 s forget the Vita, 10 s also the Bluetooth hosts */
        if (gpio_get_level(PAD_RESET_GPIO) == 0) {
            if (!reset_pressed_ms) reset_pressed_ms = now ? now : 1;
            uint32_t held = now - reset_pressed_ms;
            if (held > 3000 && paired) {
                nvs_erase_key(prefs, "token");
                nvs_commit(prefs);
                paired = false;
                memset(&replay, 0, sizeof(replay));
                have_state = false;
                ESP_LOGI(TAG, "paired Vita forgotten");
            }
            if (held > 10000) {
                if (cfg.bt_enabled) ds4_bt_forget_hosts();
                ESP_LOGI(TAG, "Bluetooth hosts forgotten, restarting");
                led_set(true);
                vTaskDelay(pdMS_TO_TICKS(800));
                esp_restart();
            }
        } else {
            reset_pressed_ms = 0;
        }

        /* LED: fast blink = no Wi-Fi, slow blink = no Bluetooth host,
         * short flash = host connected, waiting for the Vita, on = playing */
        if (!net) led_set((now / 125) % 2 == 0);
        else if (!host) led_set((now / 500) % 2 == 0);
        else if (!alive) led_set(now % 1000 < 100);
        else led_set(true);
    }
}
