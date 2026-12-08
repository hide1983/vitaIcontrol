/*
 * VitaIControl - controller over Wi-Fi through the board (see pad_wifi.h), from AirVita
 *
 * Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <pthread.h>

#include <psp2/kernel/processmgr.h>
#include <psp2/kernel/threadmgr.h>

#include "pad_wifi.h"
#include "avsec.h"
#include "net.h"
#include "i18n.h"
#include "log.h"

#define DISCOVERY_INTERVAL_US 1000000ULL
#define STATUS_TIMEOUT_US     3000000ULL
/* the sender thread resends the state 100 times a second, and at once when it
 * changes: a held button stays held even when the main loop or the Wi-Fi
 * pauses for a moment (the adapter releases everything after 900 ms of silence) */
#define RESEND_US             10000ULL
#define SENDER_TICK_US        2000

/* protocol 2: signed packets (avsec.h), as AirVita 1.06+ */
typedef avsec_pad_packet_t pad_packet_t;

/* protocol 1: boards not updated yet (VitaIControl 1.0, AirVita Pad before 1.06) */
typedef struct __attribute__((packed)) {
    char magic[4];        /* "AVP1" */
    uint32_t seq;
    uint8_t token[16];
    uint32_t buttons;
    uint8_t lx, ly, rx, ry;
    uint8_t touch;
    uint8_t flags;        /* bit 0: active */
    uint16_t reserved;
} pad_packet_v1_t;

_Static_assert(sizeof(pad_packet_v1_t) == 36, "pad packet layout (v1)");

static int sock = -1;
static uint8_t key[AVSEC_KEY_LEN], key_id[AVSEC_ID_LEN];
static int have_key;
static uint32_t seq, session;
static int old_board;              /* answers "AVPAD! 1": unsigned packets, firmware to update */
static int board_paired = 1;       /* last pairing state the board told us */
static uint64_t last_key_us;

static struct sockaddr_in pad_addr;
static int found;
static char pad_name[48];
static char pad_ip_str[32];
static struct in_addr fixed_ip;
static int have_fixed_ip;

static pthread_t sender;
static volatile int sender_run;
static pthread_mutex_t state_lock = PTHREAD_MUTEX_INITIALIZER;
static pad_packet_t cur;          /* latest state from the main loop (state_lock) */
static int cur_changed;

static uint64_t last_discovery_us, last_status_us;

static void *sender_main(void *arg);
static int usb_ok, rejected;
static int board_gap_ms = -1;
static int board_in = -1, board_out = -1;   /* presses received by the board / sent to the host */
static unsigned int presses_sent;            /* presses in the packets sent by this Vita */
static uint32_t mask_prev;   /* longest wait between two packets seen by the board, -1 = unknown */
static unsigned int packets_sent, send_errors;

static uint64_t now_us(void) { return sceKernelGetProcessTimeWide(); }

static void set_nonblocking(int fd)
{
#ifdef SO_NBIO
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NBIO, &one, sizeof(one));
#else
    int fl = fcntl(fd, F_GETFL, 0);
    if (fl >= 0) fcntl(fd, F_SETFL, fl | O_NONBLOCK);
#endif
}

int pad_wifi_init(const char *token_hex, const char *pad_ip)
{
    have_key = token_hex && strlen(token_hex) >= AVSEC_KEY_LEN * 2 && avsec_unhex(token_hex, key, sizeof(key)) == 0;
    if (have_key) avsec_id(key, key_id);
    else LOG("pad: no valid token, the board cannot be paired");
    /* a new session each launch: the board drops replayed packets */
    if (net_random(&session, sizeof(session)) != 0 || !session)
        session = (uint32_t) sceKernelGetProcessTimeWide() | 1;
    have_fixed_ip = pad_ip && pad_ip[0] && inet_pton(AF_INET, pad_ip, &fixed_ip) == 1;

    sock = socket(AF_INET, SOCK_DGRAM, 0);
    if (sock < 0) {
        LOG("pad: socket failed (errno %d)", errno);
        return -1;
    }
    int one = 1;
    setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &one, sizeof(one));
    set_nonblocking(sock);

    struct sockaddr_in any;
    memset(&any, 0, sizeof(any));
    any.sin_family = AF_INET;
    any.sin_port = 0;
    any.sin_addr.s_addr = htonl(INADDR_ANY);
    bind(sock, (struct sockaddr *) &any, sizeof(any));

    memset(&cur, 0, sizeof(cur));
    memcpy(cur.magic, "AVP2", 4);
    cur.lx = cur.ly = cur.rx = cur.ry = 128;

    sender_run = 1;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 64 * 1024);
    if (pthread_create(&sender, &attr, sender_main, NULL) != 0) {
        sender_run = 0;
        LOG("pad: sender thread failed, sending from the main loop");
    }
    pthread_attr_destroy(&attr);

    LOG("pad: Wi-Fi controller mode%s%s", have_fixed_ip ? ", adapter at " : "", have_fixed_ip ? pad_ip : "");
    return 0;
}

static void send_state(const pad_packet_t *st, int copies);

void pad_wifi_fini(void)
{
    if (sock >= 0) {
        if (sender_run) {
            sender_run = 0;
            pthread_join(sender, NULL);
        }
        /* leave the controller released on the Mac */
        pad_packet_t p;
        memset(&p, 0, sizeof(p));
        memcpy(p.magic, "AVP2", 4);
        p.lx = p.ly = p.rx = p.ry = 128;
        p.touch = cur.touch & 0xC0;
        if (found && (old_board || have_key)) {
            send_state(&p, 2);
        }
        close(sock);
        sock = -1;
    }
}

void pad_wifi_rediscover(void)
{
    found = 0;
    rejected = 0;
    old_board = 0;
    board_paired = 1;
    last_discovery_us = 0;
}

static void send_discovery(void)
{
    static const char probe[] = "AVPAD? 2\n";
    struct sockaddr_in to;
    memset(&to, 0, sizeof(to));
    to.sin_family = AF_INET;
    to.sin_port = htons(PAD_WIFI_DISCOVERY_PORT);
    to.sin_addr.s_addr = have_fixed_ip ? fixed_ip.s_addr : htonl(INADDR_BROADCAST);
    sendto(sock, probe, sizeof(probe) - 1, 0, (struct sockaddr *) &to, sizeof(to));
}

static int ends_with(const char *s, const char *end)
{
    size_t a = strlen(s), b = strlen(end);
    return a >= b && !strcmp(s + a - b, end);
}

/* the current target is a Mac's virtual controller (AirVita Pad.app) */
static int is_mac_target(void)
{
    pthread_mutex_lock(&state_lock);
    int r = ends_with(pad_name, "(Mac)");
    pthread_mutex_unlock(&state_lock);
    return r;
}

static void handle_message(char *buf, const struct sockaddr_in *from)
{
    buf[strcspn(buf, "\r\n")] = 0;
    char ip[32];
    inet_ntop(AF_INET, &from->sin_addr, ip, sizeof(ip));

    int version = 0, port = 0, paired = 1, off = 0;
    if (sscanf(buf, "AVPAD! %d %d %n", &version, &port, &off) >= 2 && port > 0 && port < 65536) {
        if (version >= 2) {
            /* "AVPAD! 2 <port> <paired> <name>" */
            int off2 = 0;
            if (sscanf(buf + off, "%d %n", &paired, &off2) >= 1) off += off2;
        }
        const char *name = off > 0 && buf[off] ? buf + off : "VitaIControl";
        /* a Mac's virtual controller ("<name> (Mac)") gives way to a real board */
        int from_mac = ends_with(name, "(Mac)");
        if (found && from_mac && !is_mac_target() &&
            pad_addr.sin_addr.s_addr != from->sin_addr.s_addr) return;
        int changed = !found || pad_addr.sin_addr.s_addr != from->sin_addr.s_addr ||
                      pad_addr.sin_port != htons(port);
        memset(&pad_addr, 0, sizeof(pad_addr));
        pad_addr.sin_family = AF_INET;
        pad_addr.sin_addr = from->sin_addr;
        pad_addr.sin_port = htons(port);
        pthread_mutex_lock(&state_lock);
        snprintf(pad_name, sizeof(pad_name), "%s", name);
        snprintf(pad_ip_str, sizeof(pad_ip_str), "%s", ip);
        pthread_mutex_unlock(&state_lock);
        found = 1;
        old_board = version < 2;
        board_paired = paired;
        last_status_us = now_us();
        if (changed) LOG("pad: board \"%s\" at %s:%d (protocol %d%s)", pad_name, ip, port, version,
                         old_board ? ", firmware to update" : paired ? "" : ", not paired yet");
    } else if (!strncmp(buf, "AVPAD+ ", 7)) {
        const char *u = strstr(buf, "usb=");
        int usb = u ? atoi(u + 4) : 0;
        if (usb != usb_ok) LOG("pad: adapter USB %s", usb ? "connected to the Mac" : "not connected");
        usb_ok = usb;
        const char *g = strstr(buf, "gap=");
        board_gap_ms = g ? atoi(g + 4) : -1;
        const char *bi = strstr(buf, " in="), *bo = strstr(buf, " out=");
        board_in = bi ? atoi(bi + 4) : -1;
        board_out = bo ? atoi(bo + 5) : -1;
        const char *pp = strstr(buf, "paired=");
        if (pp) board_paired = atoi(pp + 7);
        rejected = 0;
        last_status_us = now_us();
    } else if (!strncmp(buf, "AVPAD- ", 7)) {
        if (!rejected) LOG("pad: the adapter is paired with another Vita");
        rejected = 1;
        last_status_us = now_us();
    }
}

static void poll_incoming(void)
{
    for (int i = 0; i < 8; i++) {
        char buf[128];
        struct sockaddr_in from;
        socklen_t flen = sizeof(from);
        int r = recvfrom(sock, buf, sizeof(buf) - 1, 0, (struct sockaddr *) &from, &flen);
        if (r <= 0) break;
        buf[r] = 0;
        handle_message(buf, &from);
    }
}

static void send_state(const pad_packet_t *st, int copies)
{
    /* count the presses (same controls as the board counts) */
    uint32_t m = 0;
    if (st->flags & 1) {
        m = st->buttons & 0xF0FF;                       /* d-pad, face, SELECT, START, L3/R3 */
        if (st->buttons & 0x0500) m |= 1u << 16;        /* L / L1 */
        if (st->buttons & 0x0A00) m |= 1u << 17;        /* R / R1 */
        m |= (uint32_t) (st->touch & 0x3F) << 18;       /* rear zones, PS, touchpad */
    }
    presses_sent += __builtin_popcount(m & ~mask_prev);
    mask_prev = m;

    /* a change is sent twice (same sequence number: the board keeps the
     * first that arrives), so one lost packet does not lose a press */
    const void *data;
    int size;
    pad_packet_t p = *st;
    pad_packet_v1_t old;
    if (old_board) {
        memset(&old, 0, sizeof(old));
        memcpy(old.magic, "AVP1", 4);
        old.seq = ++seq;
        memcpy(old.token, key, sizeof(old.token));
        old.buttons = st->buttons;
        old.lx = st->lx; old.ly = st->ly; old.rx = st->rx; old.ry = st->ry;
        old.touch = st->touch;
        old.flags = st->flags;
        data = &old;
        size = sizeof(old);
    } else {
        memcpy(p.magic, "AVP2", 4);
        p.seq = ++seq;
        p.session = session;
        memcpy(p.id, key_id, sizeof(key_id));
        avsec_packet_sign(key, (uint8_t *) &p);
        data = &p;
        size = sizeof(p);
    }
    for (int i = 0; i < copies; i++) {
        if (sendto(sock, data, size, 0, (struct sockaddr *) &pad_addr, sizeof(pad_addr)) == size) {
            packets_sent++;
        } else if (send_errors++ < 5) {
            LOG("pad: sendto failed (errno %d)", errno);
        }
    }
}

/* a new board learns this Vita's key (local network only, once: it keeps the first one) */
static void send_key(void)
{
    char key_hex[AVSEC_KEY_LEN * 2 + 1], msg[64];
    avsec_hex(key, sizeof(key), key_hex);
    int n = snprintf(msg, sizeof(msg), "AVKEY 2 %s\n", key_hex);
    sendto(sock, msg, n, 0, (struct sockaddr *) &pad_addr, sizeof(pad_addr));
    LOG("pad: pairing the board with this Vita");
}

/* network side: discovery, status messages, and the input packets */
static void network_tick(uint64_t *last_send_us)
{
    poll_incoming();

    uint64_t now = now_us();
    int stale = !found || now - last_status_us > STATUS_TIMEOUT_US;
    if (stale && now - last_discovery_us >= DISCOVERY_INTERVAL_US) {
        last_discovery_us = now;
        send_discovery();
    }
    if (!found || !have_key) return;
    if (!old_board && !board_paired && now - last_key_us >= DISCOVERY_INTERVAL_US) {
        last_key_us = now;
        send_key();
    }

    pthread_mutex_lock(&state_lock);
    pad_packet_t st = cur;
    int changed = cur_changed;
    cur_changed = 0;
    pthread_mutex_unlock(&state_lock);
    if (changed || now - *last_send_us >= RESEND_US) {
        send_state(&st, changed ? 2 : 1);
        *last_send_us = now;
    }
}

static void *sender_main(void *arg)
{
    (void) arg;
    uint64_t last_send = 0;
    while (sender_run) {
        network_tick(&last_send);
        sceKernelDelayThread(SENDER_TICK_US);
    }
    return NULL;
}

void pad_wifi_submit(uint32_t buttons, uint32_t sticks, uint8_t touch_buttons, int active)
{
    if (sock < 0) return;

    pad_packet_t p;
    memset(&p, 0, sizeof(p));
    memcpy(p.magic, "AVP2", 4);
    p.buttons = active ? buttons : 0;
    p.lx = active ? (uint8_t) sticks : 128;
    p.ly = active ? (uint8_t) (sticks >> 8) : 128;
    p.rx = active ? (uint8_t) (sticks >> 16) : 128;
    p.ry = active ? (uint8_t) (sticks >> 24) : 128;
    p.touch = active ? touch_buttons : (touch_buttons & 0xC0);   /* keep only the swap options */
    p.flags = active ? 1 : 0;

    pthread_mutex_lock(&state_lock);
    if (memcmp(&p, &cur, sizeof(p))) {
        cur = p;
        cur_changed = 1;
    }
    pthread_mutex_unlock(&state_lock);

    if (!sender_run) {   /* no thread: send from here, once per frame */
        static uint64_t last_send;
        network_tick(&last_send);
    }
}

int pad_wifi_ready(void)
{
    return sock >= 0 && found && !rejected && usb_ok && now_us() - last_status_us <= STATUS_TIMEOUT_US;
}

void pad_wifi_get_status(char *out, int out_len)
{
    char pad_name_c[48], pad_ip_c[32];
    pthread_mutex_lock(&state_lock);
    snprintf(pad_name_c, sizeof(pad_name_c), "%s", pad_name);
    snprintf(pad_ip_c, sizeof(pad_ip_c), "%s", pad_ip_str);
    pthread_mutex_unlock(&state_lock);
    if (sock < 0) {
        snprintf(out, out_len, TR("Réseau indisponible", "No network"));
    } else if (!found) {
        snprintf(out, out_len, TR("Recherche de la carte VitaIControl...", "Looking for the VitaIControl board..."));
    } else if (now_us() - last_status_us > STATUS_TIMEOUT_US) {
        if (ends_with(pad_name_c, "(Mac)"))
            snprintf(out, out_len, TR("\"%s\" ne répond pas : ce Mac ne connaît pas encore cette Vita (assistant, étape PS Vita)",
                                      "\"%s\" does not answer: this Mac does not know this Vita yet (installer, PS Vita step)"), pad_name_c);
        else
            snprintf(out, out_len, TR("\"%s\" (%s) ne répond plus", "\"%s\" (%s) does not answer any more"), pad_name_c, pad_ip_c);
    } else if (!have_key) {
        snprintf(out, out_len, "%s", TR("Identifiant de la Vita invalide (token= dans config.txt)", "Invalid Vita identifier (token= in config.txt)"));
    } else if (rejected) {
        snprintf(out, out_len, TR("Carte associée à une autre Vita : maintiens BOOT 3 s sur la carte", "Board paired with another Vita: hold BOOT 3 s on the board"));
    } else if (old_board && usb_ok) {
        snprintf(out, out_len, TR("\"%s\" prête, mais son programme est ancien : mets-la à jour avec l'assistant", "\"%s\" ready, but its firmware is old: update it with the installer"),
                 pad_name_c);
    } else if (!usb_ok) {
        snprintf(out, out_len, TR("\"%s\" trouvée : branche-la en USB ou appaire-la en Bluetooth", "\"%s\" found: plug it in by USB or pair it over Bluetooth"), pad_name_c);
    } else {
        snprintf(out, out_len, TR("\"%s\" (%s) prête : la Vita est une manette", "\"%s\" (%s) ready: the Vita is a controller"),
                 pad_name_c, pad_ip_c);
    }
}

void pad_wifi_get_info(pad_wifi_info_t *info)
{
    memset(info, 0, sizeof(*info));
    pthread_mutex_lock(&state_lock);
    snprintf(info->name, sizeof(info->name), "%s", pad_name);
    snprintf(info->ip, sizeof(info->ip), "%s", pad_ip_str);
    pthread_mutex_unlock(&state_lock);
    info->found = sock >= 0 && found;
    info->stale = info->found && now_us() - last_status_us > STATUS_TIMEOUT_US;
    info->rejected = rejected;
    info->host = info->found && !info->stale && !rejected && usb_ok;
    info->packets_sent = packets_sent;
    info->gap_ms = board_gap_ms;
    info->presses_vita = presses_sent;
    info->presses_board_in = board_in;
    info->presses_board_out = board_out;
}
