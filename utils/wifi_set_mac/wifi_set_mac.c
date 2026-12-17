/*
 * wifi_set_mac: give the UNO Q Wi-Fi interface (WCN3950, ath10k_snoc) a fixed MAC address.
 *
 * The board has no Wi-Fi MAC of its own, so ath10k logs "invalid MAC address; choosing
 * random" and wlan0 gets a new address on every boot. This waits for wlan0 to appear (after
 * the modem has started the WLAN firmware) and sets the address before Android uses it.
 *
 * Address: 02:xx:xx:xx:xx:xx, the five xx bytes from an FNV-1a hash of "wlan0:" + ro.serialno
 * (fallback: SoC serial), so it is the same on every boot of the same board and differs from
 * the Bluetooth address made by bt_set_bdaddr.
 */
#define LOG_TAG "wifi_set_mac"

#include <errno.h>
#include <fcntl.h>
#include <net/if.h>
#include <net/if_arp.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cutils/properties.h>
#include <log/log.h>

#define IFACE "wlan0"
#define POLL_US 20000
#define WAIT_TRIES (300 * 1000000LL / POLL_US) /* first boot takes ~150 s to bring up wlan0 */
#define SET_TRIES 100                          /* 2 s, if the interface is busy */

static uint64_t fnv1a(const char* s) {
    uint64_t h = 1469598103934665603ULL;
    for (; *s; s++) {
        h ^= (unsigned char)*s;
        h *= 1099511628211ULL;
    }
    return h;
}

static int read_soc_serial(char* buf, size_t len) {
    int fd = open("/sys/devices/soc0/serial_number", O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t n = read(fd, buf, len - 1);
    close(fd);
    if (n <= 0) return -1;
    buf[n] = 0;
    buf[strcspn(buf, "\r\n")] = 0;
    return buf[0] ? 0 : -1;
}

int main(void) {
    char serial[PROPERTY_VALUE_MAX] = "";
    if (property_get("ro.serialno", serial, "") <= 0 && read_soc_serial(serial, sizeof(serial)) < 0) {
        ALOGE("no serial number, leaving " IFACE " with its random address");
        return 1;
    }
    char seed[PROPERTY_VALUE_MAX + 16];
    snprintf(seed, sizeof(seed), IFACE ":%s", serial);
    uint64_t h = fnv1a(seed);
    uint8_t mac[6] = {0x02, h >> 32, h >> 24, h >> 16, h >> 8, h};

    int fd = socket(AF_INET, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    if (fd < 0) {
        ALOGE("socket: %s", strerror(errno));
        return 1;
    }
    struct ifreq ifr = {0};
    strncpy(ifr.ifr_name, IFACE, IFNAMSIZ - 1);
    long long tries = 0;
    while (ioctl(fd, SIOCGIFHWADDR, &ifr) < 0) {
        if (++tries >= WAIT_TRIES) {
            ALOGE(IFACE " did not appear");
            close(fd);
            return 1;
        }
        usleep(POLL_US);
    }

    int err = 0;
    for (int i = 0; i < SET_TRIES; i++) {
        ifr.ifr_hwaddr.sa_family = ARPHRD_ETHER;
        memcpy(ifr.ifr_hwaddr.sa_data, mac, sizeof(mac));
        err = ioctl(fd, SIOCSIFHWADDR, &ifr) < 0 ? errno : 0;
        if (err != EBUSY) break;
        usleep(POLL_US);
    }
    close(fd);
    if (err) {
        ALOGE("set " IFACE " address: %s", strerror(err));
        return 1;
    }
    ALOGI(IFACE " address set to %02x:%02x:%02x:%02x:%02x:%02x", mac[0], mac[1], mac[2], mac[3],
          mac[4], mac[5]);
    return 0;
}
