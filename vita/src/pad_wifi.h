#ifndef AIRVITA_PAD_WIFI_H
#define AIRVITA_PAD_WIFI_H

#include <stdint.h>

/*
 * Controller over Wi-Fi ("pad=wifi" in config.txt).
 *
 * The buttons go to the VitaIControl board (or the AirVita Pad adapter), which
 * presents itself to the Mac, iPad or iPhone as a game controller.
 * Protocol version 2 (AirVita's, signed packets, avsec.h):
 *   discovery : broadcast "AVPAD? 2" to UDP 47821, answer "AVPAD! 2 <port> <paired> <name>"
 *   pairing   : "AVKEY 2 <key>" to a board that says paired=0 (local network)
 *   input     : 40-byte signed packets to UDP 47820, 100 per second and at once on a change
 *   status    : "AVPAD+ 2 usb=<0|1> paired=<0|1> gap= in= out=" or "AVPAD- 2 other-vita"
 * A board that answers "AVPAD! 1" (firmware not updated) gets the old 36-byte
 * unsigned packets, and the status asks to update it.
 * The main loop gives the state (pad_wifi_submit); a sender thread does the
 * network side, so a held button stays held when the main loop pauses.
 */

#define PAD_WIFI_DATA_PORT 47820
#define PAD_WIFI_DISCOVERY_PORT 47821

/* token: the 32 hex characters of agent_token; pad_ip: optional fixed address */
int pad_wifi_init(const char *token_hex, const char *pad_ip);
void pad_wifi_fini(void);

/* once per frame (keeps the latest state for the sender thread): same arguments as vitaNsPadSubmitInput, active = 0 sends
 * a neutral state (everything released) */
void pad_wifi_submit(uint32_t buttons, uint32_t sticks, uint8_t touch_buttons, int active);

/* look for the adapter again (overlay button) */
void pad_wifi_rediscover(void);

/* what the screen shows */
typedef struct {
    int found;              /* the board answered */
    int host;               /* a Mac / iPad / iPhone sees the controller ("usb=1") */
    int rejected;           /* the board is paired with another Vita */
    int stale;              /* no news from the board for 3 s */
    char name[48];
    char ip[32];
    unsigned int packets_sent;
    int gap_ms;             /* longest wait between two packets at the board (5-10 s), -1 = unknown */
    unsigned int presses_vita;  /* presses sent by this Vita */
    int presses_board_in;       /* presses received by the board, -1 = unknown (old firmware) */
    int presses_board_out;      /* presses the board sent to the Mac / iPad / iPhone */
} pad_wifi_info_t;
void pad_wifi_get_info(pad_wifi_info_t *info);

/* 1 = the adapter answers and its USB side is connected to the Mac */
int pad_wifi_ready(void);
void pad_wifi_get_status(char *out, int out_len);

#endif
