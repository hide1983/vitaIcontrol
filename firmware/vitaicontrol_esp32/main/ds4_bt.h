#pragma once
/*
 * Wireless DualShock 4 over classic Bluetooth (HID device profile).
 */
#include <stdbool.h>
#include <stdint.h>
#include "esp_err.h"
#include "controls.h"

/* starts Bluetooth: visible as "name", reconnects to the last host */
esp_err_t ds4_bt_start(const char *name);

/* a host (Mac, iPad, iPhone...) is connected */
bool ds4_bt_connected(void);

/* "short" (report 0x01) or "full" (report 0x11) reports: the host switches
 * to full reports when it reads the calibration */
bool ds4_bt_full_mode(void);

/* sends the controls; call it about every 10 ms */
void ds4_bt_send(const controls_t *c);

/* reports actually handed to the Bluetooth stack */
uint32_t ds4_bt_reports_sent(void);

/* forgets every paired host */
void ds4_bt_forget_hosts(void);

/* called every few seconds: reconnects to the last host if it went away */
void ds4_bt_poll(void);
