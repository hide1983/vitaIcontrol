/*
 * VitaIControl - wireless DualShock 4 over classic Bluetooth (ESP32 only:
 * the ESP32-S3, C3, C6... have Bluetooth LE only).
 *
 * The board registers as a Bluetooth HID game pad with the report
 * descriptor of a DualShock 4 (CUH-ZCT2) and a Device ID record
 * (Sony 054C:09CC), so hosts load their PS4 controller support.
 *
 * Like a real DS4 it starts with short reports (0x01, 9 bytes) and switches
 * to full reports (0x11, 77 bytes + CRC-32) once the host reads the
 * calibration (feature report 0x05, or 0x02).
 *
 * Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.
 */
#include <inttypes.h>
#include <stdlib.h>
#include <string.h>
#include <stdatomic.h>

#include "esp_log.h"
#include "esp_mac.h"
#include "esp_bt.h"
#include "esp_bt_main.h"
#include "esp_bt_device.h"
#include "esp_gap_bt_api.h"
#include "esp_hidd_api.h"
#include "esp_sdp_api.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#include "ds4_bt.h"

static const char *TAG = "ds4bt";

#define SONY_VENDOR_ID  0x054C
#define DS4_PRODUCT_ID  0x09CC
#define DS4_VERSION     0x0100

/* ------------------------------------------------------------------ */
/* DualShock 4, Bluetooth report descriptor                            */
/* ------------------------------------------------------------------ */

static uint8_t ds4_bt_descriptor[] = {
    0x05, 0x01, 0x09, 0x05, 0xA1, 0x01,               /* Game Pad */
    0x85, 0x01,                                       /*   short report 0x01 */
    0x09, 0x30, 0x09, 0x31, 0x09, 0x32, 0x09, 0x35,   /*   X Y Z Rz */
    0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x04, 0x81, 0x02,
    0x09, 0x39,                                       /*   hat */
    0x15, 0x00, 0x25, 0x07, 0x35, 0x00, 0x46, 0x3B, 0x01, 0x65, 0x14,
    0x75, 0x04, 0x95, 0x01, 0x81, 0x42,
    0x65, 0x00,
    0x05, 0x09, 0x19, 0x01, 0x29, 0x0E,               /*   14 buttons */
    0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x0E, 0x81, 0x02,
    0x75, 0x06, 0x95, 0x01, 0x81, 0x01,               /*   counter */
    0x05, 0x01, 0x09, 0x33, 0x09, 0x34,               /*   L2 / R2 */
    0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x02, 0x81, 0x02,
    0x06, 0x04, 0xFF,                                 /*   feature reports */
    0x85, 0x02, 0x09, 0x24, 0x95, 0x24, 0xB1, 0x02,
    0x85, 0xA3, 0x09, 0x25, 0x95, 0x30, 0xB1, 0x02,
    0x85, 0x05, 0x09, 0x26, 0x95, 0x28, 0xB1, 0x02,
    0x85, 0x06, 0x09, 0x27, 0x95, 0x34, 0xB1, 0x02,
    0x85, 0x07, 0x09, 0x28, 0x95, 0x30, 0xB1, 0x02,
    0x85, 0x08, 0x09, 0x29, 0x95, 0x2F, 0xB1, 0x02,
    0x85, 0x09, 0x09, 0x2A, 0x95, 0x13, 0xB1, 0x02,
    0x06, 0x03, 0xFF,
    0x85, 0x03, 0x09, 0x21, 0x95, 0x26, 0xB1, 0x02,
    0x85, 0x04, 0x09, 0x22, 0x95, 0x2E, 0xB1, 0x02,
    0x85, 0xF0, 0x09, 0x47, 0x95, 0x3F, 0xB1, 0x02,
    0x85, 0xF1, 0x09, 0x48, 0x95, 0x3F, 0xB1, 0x02,
    0x85, 0xF2, 0x09, 0x49, 0x95, 0x0F, 0xB1, 0x02,
    0x06, 0x00, 0xFF,                                 /*   full report 0x11 (in + out) */
    0x85, 0x11, 0x09, 0x20, 0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x4D, 0x81, 0x02,
    0x09, 0x21, 0x91, 0x02,
    0xC0,
};

static const struct { uint8_t id; uint8_t size; } feature_sizes[] = {
    { 0x02, 36 }, { 0xA3, 48 }, { 0x05, 40 }, { 0x06, 52 }, { 0x07, 48 }, { 0x08, 47 },
    { 0x09, 19 }, { 0x03, 38 }, { 0x04, 46 }, { 0xF0, 63 }, { 0xF1, 63 }, { 0xF2, 15 },
};

#define FULL_REPORT_LEN 77   /* report 0x11, after the id: 73 bytes + CRC-32 */

/* ------------------------------------------------------------------ */

static atomic_bool connected;
static atomic_bool full_mode;
static atomic_int in_flight;           /* reports given to the stack, not yet sent */
static atomic_uint reports_sent;
static bool registered;
static bool have_host;
static esp_bd_addr_t host_addr;
static uint8_t counter;
static uint16_t timestamp;
static uint8_t own_mac[6];

static uint32_t crc32_update(uint32_t crc, const uint8_t *data, size_t len)
{
    for (size_t i = 0; i < len; i++) {
        crc ^= data[i];
        for (int k = 0; k < 8; k++) crc = (crc >> 1) ^ (0xEDB88320 & (0 - (crc & 1)));
    }
    return crc;
}

/* CRC of a Bluetooth DS4 report: over the HID header byte, the report id and the data */
static uint32_t ds4_crc(uint8_t header, uint8_t id, const uint8_t *data, size_t len)
{
    uint8_t prefix[2] = { header, id };
    uint32_t crc = crc32_update(0xFFFFFFFF, prefix, 2);
    return ~crc32_update(crc, data, len);
}

static void put_le16(uint8_t *p, int16_t v)
{
    p[0] = (uint8_t) v;
    p[1] = (uint8_t) ((uint16_t) v >> 8);
}

static void put_le32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t) v;
    p[1] = (uint8_t) (v >> 8);
    p[2] = (uint8_t) (v >> 16);
    p[3] = (uint8_t) (v >> 24);
}

/* feature report for GET_REPORT; returns its size, 0 when unknown */
static uint16_t feature_report(uint8_t id, uint8_t *out)
{
    uint8_t size = 0;
    for (size_t i = 0; i < sizeof(feature_sizes) / sizeof(feature_sizes[0]); i++)
        if (feature_sizes[i].id == id) size = feature_sizes[i].size;
    if (!size) return 0;
    memset(out, 0, size);

    switch (id) {
    case 0x05:   /* calibration, Bluetooth order: bias, pitch/yaw/roll +, pitch/yaw/roll -, speed, accel */
        put_le16(out + 6, 8192);  put_le16(out + 8, 8192);  put_le16(out + 10, 8192);
        put_le16(out + 12, -8192); put_le16(out + 14, -8192); put_le16(out + 16, -8192);
        put_le16(out + 18, 540);  put_le16(out + 20, 540);
        put_le16(out + 22, 8192); put_le16(out + 24, -8192);
        put_le16(out + 26, 8192); put_le16(out + 28, -8192);
        put_le16(out + 30, 8192); put_le16(out + 32, -8192);
        put_le32(out + size - 4, ds4_crc(0xA3, id, out, size - 4));
        break;
    case 0x02:   /* calibration, USB order: bias, pitch+/-, yaw+/-, roll+/-, speed, accel */
        put_le16(out + 6, 8192);  put_le16(out + 8, -8192);
        put_le16(out + 10, 8192); put_le16(out + 12, -8192);
        put_le16(out + 14, 8192); put_le16(out + 16, -8192);
        put_le16(out + 18, 540);  put_le16(out + 20, 540);
        put_le16(out + 22, 8192); put_le16(out + 24, -8192);
        put_le16(out + 26, 8192); put_le16(out + 28, -8192);
        put_le16(out + 30, 8192); put_le16(out + 32, -8192);
        break;
    case 0xA3: { /* firmware information */
        static const char date[] = "Sep 21 2018";
        static const char time[] = "04:50:51";
        memcpy(out, date, sizeof(date) - 1);
        memcpy(out + 16, time, sizeof(time) - 1);
        put_le16(out + 34, 0x0100);   /* hardware version */
        put_le16(out + 40, 0x0801);   /* firmware version */
        put_le32(out + size - 4, ds4_crc(0xA3, id, out, size - 4));
        break;
    }
    case 0x09:   /* Bluetooth address of the controller */
        for (int i = 0; i < 6; i++) out[i] = own_mac[5 - i];
        break;
    default:
        break;
    }
    return size;
}

/* ------------------------------------------------------------------ */
/* reports                                                             */
/* ------------------------------------------------------------------ */

static uint8_t dpad_hat(const controls_t *c)
{
    if (c->up && c->right) return 1;
    if (c->down && c->right) return 3;
    if (c->down && c->left) return 5;
    if (c->up && c->left) return 7;
    if (c->up) return 0;
    if (c->right) return 2;
    if (c->down) return 4;
    if (c->left) return 6;
    return 8;
}

/* the part shared by the short and full reports (USB report layout) */
static void build_common(uint8_t *r, const controls_t *c)
{
    r[0] = c->lx; r[1] = c->ly; r[2] = c->rx; r[3] = c->ry;

    uint8_t b0 = dpad_hat(c);
    if (c->square) b0 |= 0x10;
    if (c->cross) b0 |= 0x20;
    if (c->circle) b0 |= 0x40;
    if (c->triangle) b0 |= 0x80;
    r[4] = b0;

    uint8_t b1 = 0;
    if (c->l1) b1 |= 0x01;
    if (c->r1) b1 |= 0x02;
    if (c->l2) b1 |= 0x04;
    if (c->r2) b1 |= 0x08;
    if (c->select) b1 |= 0x10;   /* Share */
    if (c->start) b1 |= 0x20;    /* Options */
    if (c->l3) b1 |= 0x40;
    if (c->r3) b1 |= 0x80;
    r[5] = b1;

    uint8_t b2 = (uint8_t) (counter << 2);
    if (c->home) b2 |= 0x01;     /* PS */
    if (c->capture) b2 |= 0x02;  /* touchpad click */
    r[6] = b2;

    r[7] = c->l2 ? 0xFF : 0x00;
    r[8] = c->r2 ? 0xFF : 0x00;
}

void ds4_bt_send(const controls_t *c)
{
    if (!atomic_load(&connected)) return;
    if (atomic_load(&in_flight) > 2) return;   /* the radio is busy: skip this one */

    esp_err_t err;
    if (atomic_load(&full_mode)) {
        uint8_t r[FULL_REPORT_LEN];
        memset(r, 0, sizeof(r));
        r[0] = 0xC0;                         /* HID + CRC, as a real DS4 */
        r[1] = 0x00;
        uint8_t *m = r + 2;                  /* USB layout from here */
        build_common(m, c);
        timestamp += 1880;                   /* 10 ms in 5.33 us units */
        m[9] = (uint8_t) timestamp;
        m[10] = (uint8_t) (timestamp >> 8);
        m[19] = (uint8_t) 8192;              /* accelerometer: resting flat, 1 g */
        m[20] = (uint8_t) (8192 >> 8);
        m[29] = 0x09;                        /* battery 95 %, no cable */
        m[32] = 1;                           /* one touch report */
        m[33] = counter;
        m[34] = 0x80;                        /* finger 1 up */
        m[38] = 0x80;                        /* finger 2 up */
        put_le32(r + FULL_REPORT_LEN - 4, ds4_crc(0xA1, 0x11, r, FULL_REPORT_LEN - 4));
        err = esp_bt_hid_device_send_report(ESP_HIDD_REPORT_TYPE_INTRDATA, 0x11, sizeof(r), r);
    } else {
        uint8_t r[9];
        build_common(r, c);
        err = esp_bt_hid_device_send_report(ESP_HIDD_REPORT_TYPE_INTRDATA, 0x01, sizeof(r), r);
    }
    if (err == ESP_OK) {
        atomic_fetch_add(&in_flight, 1);
        counter = (counter + 1) & 0x3F;
    }
}

/* ------------------------------------------------------------------ */
/* Bluetooth callbacks                                                 */
/* ------------------------------------------------------------------ */

static void set_visible(bool visible)
{
    esp_bt_gap_set_scan_mode(ESP_BT_CONNECTABLE, visible ? ESP_BT_GENERAL_DISCOVERABLE : ESP_BT_NON_DISCOVERABLE);
}

static void gap_cb(esp_bt_gap_cb_event_t event, esp_bt_gap_cb_param_t *param)
{
    switch (event) {
    case ESP_BT_GAP_AUTH_CMPL_EVT:
        if (param->auth_cmpl.stat == ESP_BT_STATUS_SUCCESS)
            ESP_LOGI(TAG, "paired with %s", (const char *) param->auth_cmpl.device_name);
        else
            ESP_LOGW(TAG, "pairing failed (%d)", param->auth_cmpl.stat);
        break;
    case ESP_BT_GAP_CFM_REQ_EVT:   /* "just works": no code to compare on a controller */
        esp_bt_gap_ssp_confirm_reply(param->cfm_req.bda, true);
        break;
    case ESP_BT_GAP_KEY_NOTIF_EVT:
        ESP_LOGI(TAG, "passkey %06" PRIu32, param->key_notif.passkey);
        break;
    case ESP_BT_GAP_PIN_REQ_EVT: { /* legacy pairing (old hosts): 0000 */
        esp_bt_pin_code_t pin = { '0', '0', '0', '0' };
        esp_bt_gap_pin_reply(param->pin_req.bda, true, 4, pin);
        break;
    }
    case ESP_BT_GAP_MODE_CHG_EVT:
        ESP_LOGI(TAG, "power mode %d, interval %u", param->mode_chg.mode, (unsigned) param->mode_chg.interval);
        break;
    default:
        break;
    }
}

static void sdp_cb(esp_sdp_cb_event_t event, esp_sdp_cb_param_t *param)
{
    (void) param;
    if (event == ESP_SDP_INIT_EVT) {
        /* Device ID record: what hosts use to recognize a DualShock 4 */
        esp_bluetooth_sdp_record_t rec;
        memset(&rec, 0, sizeof(rec));
        rec.dip.hdr.type = ESP_SDP_TYPE_DIP_SERVER;
        rec.dip.hdr.rfcomm_channel_number = -1;
        rec.dip.hdr.l2cap_psm = -1;
        rec.dip.vendor = SONY_VENDOR_ID;
        rec.dip.vendor_id_source = ESP_SDP_VENDOR_ID_SRC_USB;
        rec.dip.product = DS4_PRODUCT_ID;
        rec.dip.version = DS4_VERSION;
        rec.dip.primary_record = true;
        esp_err_t err = esp_sdp_create_record(&rec);
        if (err != ESP_OK) ESP_LOGW(TAG, "Device ID record: %s", esp_err_to_name(err));
    } else if (event == ESP_SDP_CREATE_RECORD_COMP_EVT) {
        ESP_LOGI(TAG, "Device ID record ready (Sony %04X:%04X)", SONY_VENDOR_ID, DS4_PRODUCT_ID);
    }
}

static void reply_feature(uint8_t id, uint16_t buffer_size)
{
    uint8_t data[64];
    uint16_t size = feature_report(id, data);
    if (!size) {
        esp_bt_hid_device_report_error(ESP_HID_PAR_HANDSHAKE_RSP_ERR_INVALID_REP_ID);
        ESP_LOGI(TAG, "feature 0x%02X: unknown", id);
        return;
    }
    if (buffer_size && size > buffer_size) size = buffer_size;
    esp_bt_hid_device_send_report(ESP_HIDD_REPORT_TYPE_FEATURE, id, size, data);
    if (id == 0x05 || id == 0x02) atomic_store(&full_mode, true);
    ESP_LOGI(TAG, "feature 0x%02X -> %u bytes", id, (unsigned) size);
}

static void hidd_cb(esp_hidd_cb_event_t event, esp_hidd_cb_param_t *param)
{
    switch (event) {
    case ESP_HIDD_INIT_EVT:
        if (param->init.status == ESP_HIDD_SUCCESS) {
            static esp_hidd_app_param_t app = {
                .name = "Wireless Controller",
                .description = "Game Pad",
                .provider = "Sony Interactive Entertainment",
                .subclass = ESP_HID_CLASS_GPD,
                .desc_list = ds4_bt_descriptor,
                .desc_list_len = sizeof(ds4_bt_descriptor),
            };
            static esp_hidd_qos_param_t qos = { 0 };
            esp_bt_hid_device_register_app(&app, &qos, &qos);
        } else {
            ESP_LOGE(TAG, "HID init failed (%d)", param->init.status);
        }
        break;
    case ESP_HIDD_REGISTER_APP_EVT:
        if (param->register_app.status == ESP_HIDD_SUCCESS) {
            registered = true;
            set_visible(true);
            if (param->register_app.in_use) {
                /* a host is remembered (virtual cable): reconnect to it */
                memcpy(host_addr, param->register_app.bd_addr, sizeof(esp_bd_addr_t));
                have_host = true;
                esp_bt_hid_device_connect(host_addr);
                ESP_LOGI(TAG, "reconnecting to the last host");
            }
        } else {
            ESP_LOGE(TAG, "HID registration failed (%d)", param->register_app.status);
        }
        break;
    case ESP_HIDD_OPEN_EVT:
        if (param->open.status == ESP_HIDD_SUCCESS && param->open.conn_status == ESP_HIDD_CONN_STATE_CONNECTED) {
            memcpy(host_addr, param->open.bd_addr, sizeof(esp_bd_addr_t));
            have_host = true;
            atomic_store(&full_mode, false);
            atomic_store(&in_flight, 0);
            atomic_store(&connected, true);
            set_visible(false);
            ESP_LOGI(TAG, "host connected %02x:%02x:%02x:%02x:%02x:%02x", host_addr[0], host_addr[1],
                     host_addr[2], host_addr[3], host_addr[4], host_addr[5]);
        }
        break;
    case ESP_HIDD_CLOSE_EVT:
        if (param->close.conn_status == ESP_HIDD_CONN_STATE_DISCONNECTED) {
            atomic_store(&connected, false);
            atomic_store(&full_mode, false);
            atomic_store(&in_flight, 0);
            set_visible(true);
            ESP_LOGI(TAG, "host disconnected");
        }
        break;
    case ESP_HIDD_SEND_REPORT_EVT:
        if (param->send_report.report_type != ESP_HIDD_REPORT_TYPE_FEATURE) {
            if (atomic_load(&in_flight) > 0) atomic_fetch_sub(&in_flight, 1);
            if (param->send_report.status == ESP_HIDD_SUCCESS) atomic_fetch_add(&reports_sent, 1);
        }
        break;
    case ESP_HIDD_GET_REPORT_EVT:
        if (param->get_report.report_type == ESP_HIDD_REPORT_TYPE_FEATURE)
            reply_feature(param->get_report.report_id, param->get_report.buffer_size);
        else
            esp_bt_hid_device_report_error(ESP_HID_PAR_HANDSHAKE_RSP_ERR_UNSUPPORTED_REQ);
        break;
    case ESP_HIDD_SET_REPORT_EVT:
        /* light bar / rumble (output 0x11) or settings: the Vita has none of them */
        if (param->set_report.report_id == 0x11) atomic_store(&full_mode, true);
        esp_bt_hid_device_report_error(ESP_HID_PAR_HANDSHAKE_RSP_SUCCESS);
        break;
    case ESP_HIDD_INTR_DATA_EVT:
        if (param->intr_data.report_id == 0x11) atomic_store(&full_mode, true);
        break;
    case ESP_HIDD_SET_PROTOCOL_EVT:
        ESP_LOGI(TAG, "protocol %s", param->set_protocol.protocol_mode == ESP_HIDD_BOOT_MODE ? "boot" : "report");
        break;
    case ESP_HIDD_VC_UNPLUG_EVT:
        atomic_store(&connected, false);
        have_host = false;
        set_visible(true);
        ESP_LOGI(TAG, "host unplugged the virtual cable");
        break;
    default:
        break;
    }
}

/* ------------------------------------------------------------------ */

esp_err_t ds4_bt_start(const char *name)
{
    esp_err_t err;
    esp_read_mac(own_mac, ESP_MAC_BT);

    esp_bt_controller_mem_release(ESP_BT_MODE_BLE);
    esp_bt_controller_config_t bt_cfg = BT_CONTROLLER_INIT_CONFIG_DEFAULT();
    if ((err = esp_bt_controller_init(&bt_cfg)) != ESP_OK) return err;
    if ((err = esp_bt_controller_enable(ESP_BT_MODE_CLASSIC_BT)) != ESP_OK) return err;

    esp_bluedroid_config_t bd_cfg = BT_BLUEDROID_INIT_CONFIG_DEFAULT();
    if ((err = esp_bluedroid_init_with_cfg(&bd_cfg)) != ESP_OK) return err;
    if ((err = esp_bluedroid_enable()) != ESP_OK) return err;

    esp_bt_gap_register_callback(gap_cb);
    esp_bt_gap_set_device_name(name);

    esp_bt_cod_t cod = { 0 };
    cod.major = ESP_BT_COD_MAJOR_DEV_PERIPHERAL;
    cod.minor = 0x02;   /* game pad */
    cod.service = ESP_BT_COD_SRVC_LMTD_DISCOVER;
    esp_bt_gap_set_cod(cod, ESP_BT_SET_COD_ALL);

    esp_bt_io_cap_t iocap = ESP_BT_IO_CAP_NONE;
    esp_bt_gap_set_security_param(ESP_BT_SP_IOCAP_MODE, &iocap, sizeof(iocap));

    esp_sdp_register_callback(sdp_cb);
    if ((err = esp_sdp_init()) != ESP_OK) ESP_LOGW(TAG, "SDP: %s (no Device ID record)", esp_err_to_name(err));

    esp_bt_hid_device_register_callback(hidd_cb);
    if ((err = esp_bt_hid_device_init()) != ESP_OK) return err;

    ESP_LOGI(TAG, "Bluetooth \"%s\" (DualShock 4) started", name);
    return ESP_OK;
}

bool ds4_bt_connected(void) { return atomic_load(&connected); }
bool ds4_bt_full_mode(void) { return atomic_load(&full_mode); }
uint32_t ds4_bt_reports_sent(void) { return atomic_load(&reports_sent); }

void ds4_bt_poll(void)
{
    if (registered && have_host && !atomic_load(&connected)) esp_bt_hid_device_connect(host_addr);
}

void ds4_bt_forget_hosts(void)
{
    if (!registered) return;
    if (atomic_load(&connected)) esp_bt_hid_device_virtual_cable_unplug();
    int n = esp_bt_gap_get_bond_device_num();
    if (n > 0) {
        esp_bd_addr_t *list = calloc((size_t) n, sizeof(esp_bd_addr_t));
        if (list && esp_bt_gap_get_bond_device_list(&n, list) == ESP_OK) {
            for (int i = 0; i < n; i++) esp_bt_gap_remove_bond_device(list[i]);
        }
        free(list);
    }
    have_host = false;
    ESP_LOGI(TAG, "paired hosts forgotten");
}
