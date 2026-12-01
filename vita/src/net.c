/*
 * VitaIControl - PS Vita network helpers (from AirVita's vita_net.c)
 *
 * Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <psp2/sysmodule.h>
#include <psp2/net/net.h>
#include <psp2/net/netctl.h>
#include <psp2/kernel/processmgr.h>
#include <psp2/kernel/rng.h>

#include "net.h"

#define NET_MEMORY_SIZE (1 * 1024 * 1024)

static void *net_memory;
static int net_ready;

int net_init(void)
{
    if (net_ready) return 0;
    int ret = sceSysmoduleLoadModule(SCE_SYSMODULE_NET);
    if (ret < 0) return ret;

    net_memory = malloc(NET_MEMORY_SIZE);
    if (!net_memory) return -1;
    SceNetInitParam param;
    param.memory = net_memory;
    param.size = NET_MEMORY_SIZE;
    param.flags = 0;
    ret = sceNetInit(&param);
    if (ret < 0 && (unsigned int) ret != 0x80410110) return ret;   /* EBUSY: already done */
    ret = sceNetCtlInit();
    if (ret < 0 && (unsigned int) ret != 0x80412102) return ret;   /* already done */
    net_ready = 1;
    return 0;
}

void net_term(void)
{
    if (!net_ready) return;
    sceNetCtlTerm();
    sceNetTerm();
    free(net_memory);
    net_memory = NULL;
    net_ready = 0;
}

int net_connected(void)
{
    int state = 0;
    if (sceNetCtlInetGetState(&state) < 0) return 0;
    return state == SCE_NETCTL_STATE_CONNECTED;
}

int net_ip(char *out, int out_len)
{
    SceNetCtlInfo info;
    memset(&info, 0, sizeof(info));
    if (sceNetCtlInetGetInfo(SCE_NETCTL_INFO_GET_IP_ADDRESS, &info) < 0) {
        snprintf(out, out_len, "-");
        return -1;
    }
    snprintf(out, out_len, "%s", info.ip_address);
    return 0;
}

int net_ssid(char *out, int out_len)
{
    SceNetCtlInfo info;
    memset(&info, 0, sizeof(info));
    if (sceNetCtlInetGetInfo(SCE_NETCTL_INFO_GET_SSID, &info) < 0) {
        out[0] = 0;
        return -1;
    }
    snprintf(out, out_len, "%s", info.ssid);
    return 0;
}

int net_random(void *buf, unsigned int len)
{
    unsigned char *p = buf;
    while (len) {
        unsigned int chunk = len > 64 ? 64 : len;
        if (sceKernelGetRandomNumber(p, chunk) < 0) {
            for (unsigned int i = 0; i < chunk; i++) {
                SceUInt64 t = sceKernelGetProcessTimeWide();
                p[i] = (unsigned char) (t ^ (t >> 8) ^ (t >> 16) ^ (i * 151));
            }
        }
        p += chunk;
        len -= chunk;
    }
    return 0;
}
