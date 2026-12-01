#ifndef VIC_NET_H
#define VIC_NET_H

/* PS Vita network: the Wi-Fi is chosen in the system settings */
int net_init(void);
void net_term(void);
int net_connected(void);
int net_ip(char *out, int out_len);
/* name of the Wi-Fi the Vita is on ("" if none) */
int net_ssid(char *out, int out_len);
int net_random(void *buf, unsigned int len);

#endif
