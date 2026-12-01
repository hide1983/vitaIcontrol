/*
 * VitaIControl for PS Vita - the Vita as a game controller.
 *
 * Sends the buttons, sticks and rear touchpad to the VitaIControl board
 * (ESP32 / ESP32-S3) over Wi-Fi; the board is the controller seen by the
 * Mac, iPad or iPhone (wired PS4, or Bluetooth). Same protocol as AirVita
 * with pad=wifi (pad_wifi.c), without the screen mirroring.
 *
 *   - Wi-Fi: the one chosen in Settings > Network (the board's access point,
 *     or the same network as the board)
 *   - rear touchpad: top = L2 / R2, bottom = L3 / R3
 *   - on the screen: PS, touchpad click, L1/L2 and R1/R2 swaps, search again
 *   - SELECT + START held 2 s: quit
 *
 * Settings: ux0:data/VitaIControl/config.txt
 *   token=<32 hex>   identifies this Vita (the board pairs with it); taken from
 *                    AirVita's agent_token when there is one, so that a board
 *                    already paired with AirVita accepts this app too
 *   pad_ip=<ip>      fixed address of the board (optional; 192.168.4.1 for
 *                    its access point); otherwise found by broadcast
 *   swap_l, swap_r   L1 <-> L2 / R1 <-> R2
 *   lang=fr|en
 *
 * Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <psp2/kernel/processmgr.h>
#include <psp2/kernel/threadmgr.h>
#include <psp2/ctrl.h>
#include <psp2/touch.h>
#include <psp2/io/stat.h>
#include <vita2d.h>

#include "i18n.h"
#include "log.h"
#include "net.h"
#include "pad_wifi.h"
#include "touch_map.h"
#include "ui.h"

#define CONFIG_PATH        AIRVITA_DATA_DIR "/config.txt"
#define AIRVITA_CONFIG     "ux0:data/AirVita/config.txt"
#define EXIT_HOLD_FRAMES   120   /* 2 s at 60 frames a second */

volatile int i18n_en;

static struct {
    char token[40];
    char pad_ip[32];
    uint8_t options;   /* VITA_NS_TOUCH_SWAP_LEFT / _RIGHT */
} cfg;

/* ------------------------------------------------------------------ */
/* settings                                                            */
/* ------------------------------------------------------------------ */

static int token_valid(const char *t)
{
    if (strlen(t) != 32) return 0;
    for (int i = 0; i < 32; i++) {
        char c = t[i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) return 0;
    }
    return 1;
}

/* value of "key=" in a key=value file, "" if absent */
static int read_key(const char *path, const char *key, char *out, int out_len)
{
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    char line[256];
    int found = 0;
    size_t klen = strlen(key);
    while (fgets(line, sizeof(line), f)) {
        line[strcspn(line, "\r\n")] = 0;
        if (!strncmp(line, key, klen) && line[klen] == '=') {
            snprintf(out, out_len, "%s", line + klen + 1);
            found = 1;
        }
    }
    fclose(f);
    return found;
}

static void config_save(void)
{
    sceIoMkdir(AIRVITA_DATA_DIR, 0777);
    FILE *f = fopen(CONFIG_PATH, "w");
    if (!f) return;
    fprintf(f, "token=%s\npad_ip=%s\nswap_l=%d\nswap_r=%d\nlang=%s\n", cfg.token, cfg.pad_ip,
            (cfg.options & VITA_NS_TOUCH_SWAP_LEFT) ? 1 : 0, (cfg.options & VITA_NS_TOUCH_SWAP_RIGHT) ? 1 : 0,
            i18n_en ? "en" : "fr");
    fclose(f);
}

static void config_load(void)
{
    char v[64];
    memset(&cfg, 0, sizeof(cfg));
    i18n_en = 0;
    read_key(CONFIG_PATH, "token", cfg.token, sizeof(cfg.token));
    read_key(CONFIG_PATH, "pad_ip", cfg.pad_ip, sizeof(cfg.pad_ip));
    if (read_key(CONFIG_PATH, "swap_l", v, sizeof(v)) && atoi(v)) cfg.options |= VITA_NS_TOUCH_SWAP_LEFT;
    if (read_key(CONFIG_PATH, "swap_r", v, sizeof(v)) && atoi(v)) cfg.options |= VITA_NS_TOUCH_SWAP_RIGHT;
    if (read_key(CONFIG_PATH, "lang", v, sizeof(v))) i18n_en = !strcmp(v, "en");
    else if (read_key(AIRVITA_CONFIG, "lang", v, sizeof(v))) i18n_en = !strcmp(v, "en");

    int changed = 0;
    if (!token_valid(cfg.token)) {
        /* AirVita's identity: a board already paired with AirVita accepts us */
        if (read_key(AIRVITA_CONFIG, "agent_token", cfg.token, sizeof(cfg.token)) && token_valid(cfg.token)) {
            LOG("token taken from AirVita");
        } else {
            unsigned char rnd[16];
            net_random(rnd, sizeof(rnd));
            for (int i = 0; i < 16; i++) sprintf(cfg.token + i * 2, "%02x", rnd[i]);
            LOG("new token");
        }
        changed = 1;
    }
    if (changed || !read_key(CONFIG_PATH, "lang", v, sizeof(v))) config_save();
}

/* ------------------------------------------------------------------ */
/* touch                                                               */
/* ------------------------------------------------------------------ */

/* rear touchpad -> L2 / R2 (top) and L3 / R3 (bottom), as in AirVita */
static uint8_t rear_touch_buttons(const SceTouchData *rear)
{
    uint8_t b = 0;
    for (SceUInt32 i = 0; i < rear->reportNum && i < SCE_TOUCH_MAX_REPORT; i++) {
        int left = rear->report[i].x < 960;
        int top = rear->report[i].y < 500;
        if (top) b |= left ? VITA_NS_TOUCH_ZL : VITA_NS_TOUCH_ZR;
        else b |= left ? VITA_NS_TOUCH_L3 : VITA_NS_TOUCH_R3;
    }
    return b;
}

typedef struct { int x, y, w, h; } rect_t;

static int in_rect(const rect_t *r, int x, int y)
{
    return x >= r->x && x < r->x + r->w && y >= r->y && y < r->y + r->h;
}

/* front touch: is a finger on this rectangle (screen coordinates)? */
static int touched(const SceTouchData *front, const rect_t *r)
{
    for (SceUInt32 i = 0; i < front->reportNum && i < SCE_TOUCH_MAX_REPORT; i++)
        if (in_rect(r, front->report[i].x / 2, front->report[i].y / 2)) return 1;
    return 0;
}

/* on-screen buttons */
enum { B_PS, B_TOUCHPAD, B_SWAP_L, B_SWAP_R, B_SEARCH, B_LANG, B_COUNT };
static const rect_t buttons[B_COUNT] = {
    { 28, 452, 132, 64 },    /* PS */
    { 172, 452, 172, 64 },   /* touchpad click */
    { 356, 452, 140, 64 },   /* L1 <-> L2 */
    { 508, 452, 140, 64 },   /* R1 <-> R2 */
    { 660, 452, 176, 64 },   /* search again */
    { 848, 452, 84, 64 },    /* FR | EN */
};

/* ------------------------------------------------------------------ */
/* drawing                                                             */
/* ------------------------------------------------------------------ */

static void draw_button(vita2d_pgf *font, const rect_t *r, const char *label, int down, int on)
{
    unsigned int bg = down ? UI_TILE_DOWN : on ? ui_alpha(UI_ACCENT, 170) : UI_TILE;
    ui_round_rect(r->x, r->y, r->w, r->h, 16, bg);
    ui_text_centered(font, r->x, r->w, r->y + r->h / 2 + 8, 0.78f, UI_TEXT, label);
}

static void draw_dot(float x, float y, float radius, int on, unsigned int color)
{
    vita2d_draw_fill_circle(x, y, radius, on ? color : UI_TRACK);
}

static void draw_stick(float cx, float cy, uint8_t sx, uint8_t sy, int pressed)
{
    vita2d_draw_fill_circle(cx, cy, 34, UI_TRACK);
    vita2d_draw_fill_circle(cx, cy, 31, RGBA8(30, 41, 59, 255));
    float dx = ((int) sx - 128) / 128.0f * 22, dy = ((int) sy - 128) / 128.0f * 22;
    vita2d_draw_fill_circle(cx + dx, cy + dy, 13, pressed ? UI_ACCENT : UI_MUTED);
}

/* live view of the controller: what is sent to the board */
static void draw_controller(vita2d_pgf *font, const SceCtrlData *pad, uint8_t touch, int x, int y)
{
    uint32_t b = pad->buttons;
    int l1 = (b & SCE_CTRL_LTRIGGER) != 0, r1 = (b & SCE_CTRL_RTRIGGER) != 0;
    int l2 = (touch & VITA_NS_TOUCH_ZL) != 0, r2 = (touch & VITA_NS_TOUCH_ZR) != 0;
    if (touch & VITA_NS_TOUCH_SWAP_LEFT) { int t = l1; l1 = l2; l2 = t; }
    if (touch & VITA_NS_TOUCH_SWAP_RIGHT) { int t = r1; r1 = r2; r2 = t; }

    ui_round_rect(x, y, 420, 250, 22, UI_CARD);
    /* shoulders */
    ui_round_rect(x + 24, y + 16, 60, 22, 11, l2 ? UI_ACCENT : UI_TRACK);
    ui_round_rect(x + 92, y + 16, 60, 22, 11, l1 ? UI_ACCENT : UI_TRACK);
    ui_round_rect(x + 268, y + 16, 60, 22, 11, r1 ? UI_ACCENT : UI_TRACK);
    ui_round_rect(x + 336, y + 16, 60, 22, 11, r2 ? UI_ACCENT : UI_TRACK);
    ui_text_centered(font, x + 24, 60, y + 33, 0.6f, UI_TEXT, "L2");
    ui_text_centered(font, x + 92, 60, y + 33, 0.6f, UI_TEXT, "L1");
    ui_text_centered(font, x + 268, 60, y + 33, 0.6f, UI_TEXT, "R1");
    ui_text_centered(font, x + 336, 60, y + 33, 0.6f, UI_TEXT, "R2");
    /* d-pad */
    float dx = x + 80, dy = y + 100;
    draw_dot(dx, dy - 26, 13, b & SCE_CTRL_UP, UI_CYAN);
    draw_dot(dx, dy + 26, 13, b & SCE_CTRL_DOWN, UI_CYAN);
    draw_dot(dx - 26, dy, 13, b & SCE_CTRL_LEFT, UI_CYAN);
    draw_dot(dx + 26, dy, 13, b & SCE_CTRL_RIGHT, UI_CYAN);
    /* face buttons, in their PlayStation colors */
    float fx = x + 340, fy = y + 100;
    draw_dot(fx, fy - 26, 13, b & SCE_CTRL_TRIANGLE, RGBA8(52, 211, 153, 255));
    draw_dot(fx + 26, fy, 13, b & SCE_CTRL_CIRCLE, RGBA8(248, 113, 113, 255));
    draw_dot(fx, fy + 26, 13, b & SCE_CTRL_CROSS, RGBA8(96, 165, 250, 255));
    draw_dot(fx - 26, fy, 13, b & SCE_CTRL_SQUARE, RGBA8(244, 114, 182, 255));
    /* middle: SELECT / START / PS / touchpad */
    ui_round_rect(x + 150, y + 64, 50, 18, 9, (b & SCE_CTRL_SELECT) ? UI_ACCENT : UI_TRACK);
    ui_round_rect(x + 220, y + 64, 50, 18, 9, (b & SCE_CTRL_START) ? UI_ACCENT : UI_TRACK);
    ui_text_centered(font, x + 140, 70, y + 104, 0.55f, UI_MUTED, "SELECT");
    ui_text_centered(font, x + 210, 70, y + 104, 0.55f, UI_MUTED, "START");
    draw_dot(x + 185, y + 130, 11, touch & VITA_NS_TOUCH_CAPTURE, UI_WARN);
    draw_dot(x + 235, y + 130, 11, touch & VITA_NS_TOUCH_HOME, UI_OK);
    /* sticks (L3 / R3 from the rear touchpad) */
    draw_stick(x + 140, y + 190, pad->lx, pad->ly, touch & VITA_NS_TOUCH_L3);
    draw_stick(x + 280, y + 190, pad->rx, pad->ry, touch & VITA_NS_TOUCH_R3);
}

static void draw_message(vita2d_pgf *font, const char *title, const char *msg)
{
    vita2d_start_drawing();
    vita2d_clear_screen();
    ui_begin_frame();
    ui_background(0);
    ui_round_rect(170, 176, 620, 192, 24, UI_CARD);
    ui_text_centered(font, 170, 620, 236, 1.3f, UI_TEXT, title);
    ui_text_wrap(font, 200, 282, 560, 28, 0.76f, UI_MUTED, msg, 1, 3);
    vita2d_end_drawing();
    vita2d_swap_buffers();
}

/* ------------------------------------------------------------------ */

int main(void)
{
    log_init();
    LOG("VitaIControl starting");
    config_load();

    sceCtrlSetSamplingMode(SCE_CTRL_MODE_ANALOG_WIDE);
    sceTouchSetSamplingState(SCE_TOUCH_PORT_FRONT, SCE_TOUCH_SAMPLING_STATE_START);
    sceTouchSetSamplingState(SCE_TOUCH_PORT_BACK, SCE_TOUCH_SAMPLING_STATE_START);

    if (vita2d_init() < 0) {
        LOG("vita2d_init failed");
        return 1;
    }
    vita2d_set_clear_color(RGBA8(13, 18, 36, 255));
    vita2d_set_vblank_wait(1);
    vita2d_pgf *font = vita2d_load_default_pgf();

    int ret = net_init();
    if (ret < 0) {
        LOG("network init failed: 0x%08X", ret);
        draw_message(font, "VitaIControl", TR("Impossible de démarrer le réseau.", "Cannot start the network."));
        sceKernelDelayThread(5 * 1000 * 1000);
        goto out;
    }

    int pad_started = 0, was_connected = 0;
    int exit_hold = 0;
    /* press counters: baselines, reset by touching the status card */
    int have_base = 0, prev_card_touch = 0;
    unsigned int base_vita = 0;
    int base_in = 0, base_out = 0;
    int prev_touch[B_COUNT] = { 0 };
    char status[160], ip[32], ssid[40];

    for (;;) {
        sceKernelPowerTick(SCE_KERNEL_POWER_TICK_DEFAULT);   /* no sleep, no screen dimming */

        SceCtrlData pad;
        memset(&pad, 0, sizeof(pad));
        sceCtrlPeekBufferPositive(0, &pad, 1);
        SceTouchData front, rear;
        memset(&front, 0, sizeof(front));
        memset(&rear, 0, sizeof(rear));
        sceTouchPeek(SCE_TOUCH_PORT_FRONT, &front, 1);
        sceTouchPeek(SCE_TOUCH_PORT_BACK, &rear, 1);

        /* network */
        int connected = net_connected();
        if (connected && !pad_started) {
            net_ip(ip, sizeof(ip));
            LOG("Wi-Fi connected, IP %s", ip);
            pad_wifi_init(cfg.token, cfg.pad_ip);
            pad_started = 1;
        } else if (connected && !was_connected && pad_started) {
            LOG("Wi-Fi back: looking for the board again");
            pad_wifi_rediscover();
        }
        was_connected = connected;

        /* on-screen buttons */
        int down[B_COUNT];
        for (int i = 0; i < B_COUNT; i++) down[i] = touched(&front, &buttons[i]);
        if (down[B_SWAP_L] && !prev_touch[B_SWAP_L]) { cfg.options ^= VITA_NS_TOUCH_SWAP_LEFT; config_save(); }
        if (down[B_SWAP_R] && !prev_touch[B_SWAP_R]) { cfg.options ^= VITA_NS_TOUCH_SWAP_RIGHT; config_save(); }
        if (down[B_SEARCH] && !prev_touch[B_SEARCH] && pad_started) pad_wifi_rediscover();
        if (down[B_LANG] && !prev_touch[B_LANG]) { i18n_en = !i18n_en; config_save(); }
        memcpy(prev_touch, down, sizeof(prev_touch));

        uint8_t touch = rear_touch_buttons(&rear) | cfg.options;
        if (down[B_PS]) touch |= VITA_NS_TOUCH_HOME;
        if (down[B_TOUCHPAD]) touch |= VITA_NS_TOUCH_CAPTURE;

        /* to the board (a sender thread resends it 100 times a second) */
        if (pad_started) {
            uint32_t sticks = (uint32_t) pad.lx | ((uint32_t) pad.ly << 8) | ((uint32_t) pad.rx << 16) |
                              ((uint32_t) pad.ry << 24);
            pad_wifi_submit(pad.buttons, sticks, touch, 1);
        }

        /* SELECT + START held 2 s: quit */
        if ((pad.buttons & (SCE_CTRL_SELECT | SCE_CTRL_START)) == (SCE_CTRL_SELECT | SCE_CTRL_START)) {
            if (++exit_hold >= EXIT_HOLD_FRAMES) break;
        } else {
            exit_hold = 0;
        }

        /* screen */
        pad_wifi_info_t info;
        memset(&info, 0, sizeof(info));
        if (pad_started) pad_wifi_get_info(&info);
        static const rect_t status_card = { 28, 104, 440, 330 };
        int card_touch = touched(&front, &status_card);
        if (info.found && info.presses_board_in >= 0 && (!have_base || (card_touch && !prev_card_touch))) {
            base_vita = info.presses_vita;
            base_in = info.presses_board_in;
            base_out = info.presses_board_out;
            have_base = 1;
        }
        prev_card_touch = card_touch;
        unsigned int orb;
        int pulse = 0;
        if (!connected) {
            orb = UI_BAD;
            snprintf(status, sizeof(status), "%s", TR("Pas de Wi-Fi", "No Wi-Fi"));
        } else {
            pad_wifi_get_status(status, sizeof(status));
            orb = info.rejected ? UI_BAD : info.host ? UI_OK : info.found && !info.stale ? UI_CYAN : UI_WARN;
            pulse = !info.host;
        }

        vita2d_start_drawing();
        vita2d_clear_screen();
        ui_begin_frame();
        ui_background(0);

        ui_text_bold(font, 32, 52, 1.35f, UI_TEXT, "VitaIControl");
        ui_text(font, 32, 80, 0.72f, UI_MUTED, TR("La PS Vita comme manette", "The PS Vita as a controller"));

        /* status card */
        ui_round_rect(28, 104, 440, 330, 22, UI_CARD);
        ui_orb(68, 148, orb, pulse);
        ui_text_wrap(font, 100, 140, 350, 26, 0.8f, UI_TEXT, status, 0, 3);
        int y = 236;
        int gap_warning = 0;
        if (connected) {
            net_ip(ip, sizeof(ip));
            net_ssid(ssid, sizeof(ssid));
            char line[96];
            snprintf(line, sizeof(line), "Wi-Fi : %s  ·  %s", ssid[0] ? ssid : "?", ip);
            ui_text_fit(font, 52, y, 400, 0.7f, UI_MUTED, line);
            y += 30;
            if (info.found) {
                snprintf(line, sizeof(line), TR("Carte : %s (%s)", "Board: %s (%s)"), info.name, info.ip);
                ui_text_fit(font, 52, y, 400, 0.7f, UI_MUTED, line);
                y += 30;
            }
            if (info.found && !info.stale && have_base && info.presses_board_in >= 0) {
                /* where presses get lost or doubled: Vita -> board -> host */
                int pv = (int) (info.presses_vita - base_vita);
                int pi = info.presses_board_in - base_in, po = info.presses_board_out - base_out;
                snprintf(line, sizeof(line), TR("Appuis : Vita %d · carte reçus %d · envoyés %d", "Presses: Vita %d · board got %d · sent %d"), pv, pi, po);
                vita2d_draw_fill_circle(58, y - 6, 6, (pv == pi && pi == po) ? UI_OK : UI_WARN);
                ui_text_fit(font, 72, y, 380, 0.7f, UI_MUTED, line);
                y += 28;
            }
            if (info.found && !info.stale && info.gap_ms >= 0) {
                /* Wi-Fi delays: a button released late becomes a long press, that games repeat */
                unsigned int c = info.gap_ms < 60 ? UI_OK : info.gap_ms < 150 ? UI_WARN : UI_BAD;
                snprintf(line, sizeof(line), TR("Délai Wi-Fi max : %d ms", "Max Wi-Fi delay: %d ms"), info.gap_ms);
                vita2d_draw_fill_circle(58, y - 6, 6, c);
                ui_text_fit(font, 72, y, 380, 0.7f, UI_MUTED, line);
                y += 28;
                if (info.gap_ms >= 150) {
                    gap_warning = 1;
                    ui_text_wrap(font, 52, y, 396, 22, 0.6f, UI_WARN,
                                 TR("Trop de retard : les touches peuvent se répéter. Désactive « Utiliser le Wi-Fi en mode d'économie d'énergie » (Paramètres > Économie d'énergie), rapproche la Vita de la box, ou passe la carte en point d'accès.",
                                    "Too much delay: buttons may repeat. Turn off \"Use Wi-Fi in Power Save Mode\" (Settings > Power Save Settings), move the Vita closer to the router, or switch the board to access point mode."),
                                 0, 3);
                }
            }
            if (!info.found) {
                ui_text_wrap(font, 52, y, 396, 24, 0.66f, UI_DIM,
                             TR("La carte doit être sur le même Wi-Fi que la Vita. Point d'accès de la carte : choisis « VitaIControl… » dans Paramètres > Réseau.",
                                "The board must be on the same Wi-Fi as the Vita. Board's access point: choose \"VitaIControl…\" in Settings > Network."),
                             0, 4);
            }
        } else {
            ui_text_wrap(font, 52, y, 396, 26, 0.7f, UI_MUTED,
                         TR("Connecte la Vita au Wi-Fi dans Paramètres > Réseau > Paramètres Wi-Fi : le réseau de la carte (« VitaIControl… ») ou celui où elle est branchée. Puis reviens ici.",
                            "Connect the Vita to the Wi-Fi in Settings > Network > Wi-Fi Settings: the board's network (\"VitaIControl…\") or the one it is on. Then come back here."),
                         0, 6);
        }
        if (!gap_warning)
            ui_text_fit(font, 52, 418, 400, 0.62f, UI_DIM,
                    TR("Pavé arrière : haut = L2 / R2, bas = L3 / R3", "Rear touchpad: top = L2 / R2, bottom = L3 / R3"));

        draw_controller(font, &pad, touch, 504, 104);
        if (exit_hold > 0) {
            ui_progress(504, 380, 420, 10, (float) exit_hold / EXIT_HOLD_FRAMES, UI_TRACK, UI_BAD);
            ui_text(font, 504, 414, 0.66f, UI_MUTED, TR("Fermeture...", "Closing..."));
        } else {
            ui_text(font, 504, 400, 0.66f, UI_DIM, TR("SELECT + START 2 s : quitter", "SELECT + START 2 s: quit"));
        }

        draw_button(font, &buttons[B_PS], "PS", down[B_PS], 0);
        draw_button(font, &buttons[B_TOUCHPAD], TR("Pavé tactile", "Touchpad"), down[B_TOUCHPAD], 0);
        draw_button(font, &buttons[B_SWAP_L], "L1 / L2", down[B_SWAP_L], cfg.options & VITA_NS_TOUCH_SWAP_LEFT);
        draw_button(font, &buttons[B_SWAP_R], "R1 / R2", down[B_SWAP_R], cfg.options & VITA_NS_TOUCH_SWAP_RIGHT);
        draw_button(font, &buttons[B_SEARCH], TR("Rechercher", "Search"), down[B_SEARCH], 0);
        draw_button(font, &buttons[B_LANG], i18n_en ? "EN" : "FR", down[B_LANG], 0);

        vita2d_end_drawing();
        vita2d_swap_buffers();
    }

out:
    LOG("VitaIControl stopping");
    pad_wifi_fini();   /* leaves the controller released */
    net_term();
    if (font) vita2d_free_pgf(font);
    vita2d_fini();
    log_close();
    sceKernelExitProcess(0);
    return 0;
}
