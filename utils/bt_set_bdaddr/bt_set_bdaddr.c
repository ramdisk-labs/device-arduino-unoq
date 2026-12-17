/*
 * bt_set_bdaddr: give the UNO Q Bluetooth controller (WCN3988, hci_uart/btqca) a fixed
 * public address.
 *
 * The chip has no valid address of its own, so the kernel registers hci0 as
 * "unconfigured" and waits for userspace to set one (Linux does this with
 * `btmgmt public-addr`). Unconfigured controllers are left out of the mgmt index list,
 * so Android's default Bluetooth HAL waits for hci0 forever and the stack aborts with
 * "Can't start stack, last instance: starting HciHal".
 *
 * This sends MGMT_OP_SET_PUBLIC_ADDRESS to hci0. The kernel writes the address to the
 * chip, marks hci0 configured and announces it (Index Added), which releases the HAL.
 *
 * Address: 02:xx:xx:xx:xx:xx, the five xx bytes from an FNV-1a hash of ro.serialno
 * (fallback: SoC serial), so it is the same on every boot of the same board.
 */
#define LOG_TAG "bt_set_bdaddr"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <cutils/properties.h>
#include <log/log.h>

#define BTPROTO_HCI 1
#define HCI_DEV_NONE 0xffff
#define HCI_CHANNEL_CONTROL 3

#define MGMT_OP_READ_INFO 0x0004
#define MGMT_OP_READ_CONFIG_INFO 0x0037
#define MGMT_SETTING_POWERED 0x00000001
#define MGMT_OP_SET_PUBLIC_ADDRESS 0x0039
#define MGMT_EV_CMD_COMPLETE 0x0001
#define MGMT_EV_CMD_STATUS 0x0002
#define MGMT_EV_INDEX_ADDED 0x0004
#define MGMT_OPTION_PUBLIC_ADDRESS 0x00000002
#define MGMT_STATUS_INVALID_INDEX 0x11

struct sockaddr_hci {
    sa_family_t hci_family;
    unsigned short hci_dev;
    unsigned short hci_channel;
};

struct mgmt_hdr {
    uint16_t opcode;
    uint16_t index;
    uint16_t len;
} __attribute__((packed));

static const uint16_t kIndex = 0; /* hci0 */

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

/* Send one mgmt command and wait for its Command Complete/Status. Returns the mgmt
 * status (0 = success) or -1, and copies any reply parameters into rsp. */
static int mgmt_cmd(int fd, uint16_t op, const void* param, uint16_t plen, uint8_t* rsp,
                    size_t rsp_len) {
    uint8_t buf[sizeof(struct mgmt_hdr) + 64];
    struct mgmt_hdr* hdr = (struct mgmt_hdr*)buf;
    hdr->opcode = op;
    hdr->index = kIndex;
    hdr->len = plen;
    if (plen) memcpy(buf + sizeof(*hdr), param, plen);
    if (write(fd, buf, sizeof(*hdr) + plen) < 0) {
        ALOGE("write op 0x%04x: %s", op, strerror(errno));
        return -1;
    }
    for (int tries = 0; tries < 50; tries++) {
        struct pollfd p = {.fd = fd, .events = POLLIN};
        if (poll(&p, 1, 2000) <= 0) break;
        uint8_t ev[512];
        ssize_t n = read(fd, ev, sizeof(ev));
        if (n < (ssize_t)(sizeof(struct mgmt_hdr) + 3)) continue;
        struct mgmt_hdr* eh = (struct mgmt_hdr*)ev;
        uint16_t evop = ev[6] | (ev[7] << 8);
        if ((eh->opcode != MGMT_EV_CMD_COMPLETE && eh->opcode != MGMT_EV_CMD_STATUS) ||
            evop != op)
            continue; /* unrelated event */
        uint8_t status = ev[8];
        if (rsp && eh->opcode == MGMT_EV_CMD_COMPLETE) {
            size_t got = n - sizeof(struct mgmt_hdr) - 3;
            memcpy(rsp, ev + sizeof(struct mgmt_hdr) + 3, got < rsp_len ? got : rsp_len);
        }
        return status;
    }
    ALOGE("no reply to op 0x%04x", op);
    return -1;
}

int main(void) {
    /* 1. Wait for hci0 (hci_uart probes from the initrd, normally long done). */
    struct stat st;
    for (int i = 0; stat("/sys/class/bluetooth/hci0", &st) != 0; i++) {
        if (i >= 20) {
            ALOGE("hci0 did not appear in 10 s, giving up");
            return 1;
        }
        usleep(500 * 1000);
    }

    /* 2. Fixed address from the board serial. */
    char serial[PROPERTY_VALUE_MAX] = {0};
    property_get("ro.serialno", serial, "");
    if (!serial[0] && read_soc_serial(serial, sizeof(serial)) != 0) {
        ALOGE("no board serial (ro.serialno, soc0), giving up");
        return 1;
    }
    uint64_t h = fnv1a(serial);
    /* printed order a[0]:a[1]:...:a[5]; mgmt wants it little-endian (a[5] first) */
    uint8_t a[6] = {0x02, (uint8_t)(h >> 32), (uint8_t)(h >> 24), (uint8_t)(h >> 16),
                    (uint8_t)(h >> 8), (uint8_t)h};
    uint8_t le[6];
    for (int i = 0; i < 6; i++) le[i] = a[5 - i];

    int fd = socket(AF_BLUETOOTH, SOCK_RAW | SOCK_CLOEXEC, BTPROTO_HCI);
    if (fd < 0) {
        ALOGE("mgmt socket: %s", strerror(errno));
        return 1;
    }
    struct sockaddr_hci addr = {
            .hci_family = AF_BLUETOOTH, .hci_dev = HCI_DEV_NONE,
            .hci_channel = HCI_CHANNEL_CONTROL};
    if (bind(fd, (struct sockaddr*)&addr, sizeof(addr)) < 0) {
        ALOGE("mgmt bind: %s", strerror(errno));
        close(fd);
        return 1;
    }

    /* 3. Only act if the controller actually wants a public address. */
    uint8_t cfg[10] = {0}; /* manufacturer(2) supported_options(4) missing_options(4) */
    int s;
    /* While btqca is still loading firmware (HCI_SETUP) the kernel answers Invalid Index;
     * retry for up to 10 s. */
    for (int i = 0;; i++) {
        s = mgmt_cmd(fd, MGMT_OP_READ_CONFIG_INFO, NULL, 0, cfg, sizeof(cfg));
        if (s != MGMT_STATUS_INVALID_INDEX || i >= 20) break;
        usleep(500 * 1000);
    }
    if (s != 0) {
        ALOGE("Read Config Info failed (status %d)", s);
        close(fd);
        return 1;
    }
    uint32_t supported = cfg[2] | cfg[3] << 8 | cfg[4] << 16 | (uint32_t)cfg[5] << 24;
    uint32_t missing = cfg[6] | cfg[7] << 8 | cfg[8] << 16 | (uint32_t)cfg[9] << 24;
    ALOGI("hci0 config: supported 0x%x missing 0x%x", supported, missing);
    if (!(supported & MGMT_OPTION_PUBLIC_ADDRESS)) {
        ALOGI("hci0 cannot take a public address; nothing to do");
        close(fd);
        return 0;
    }
    if (!(missing & MGMT_OPTION_PUBLIC_ADDRESS)) {
        /* Configured anyway: depending on how the boot-time setup went, btqca sometimes
         * accepts the chip's placeholder address (00:00:00:00:5A:AD, same on every board).
         * Replace any address that is not ours, as long as the controller is powered off. */
        uint8_t info[20] = {0}; /* bdaddr(6) version(1) manuf(2) supported(4) current(4) */
        s = mgmt_cmd(fd, MGMT_OP_READ_INFO, NULL, 0, info, sizeof(info));
        if (s != 0) {
            ALOGE("Read Info failed (status %d)", s);
            close(fd);
            return 1;
        }
        uint32_t current = info[13] | info[14] << 8 | info[15] << 16 | (uint32_t)info[16] << 24;
        if (!memcmp(info, le, 6)) {
            ALOGI("hci0 already has our address; nothing to do");
            close(fd);
            return 0;
        }
        if (current & MGMT_SETTING_POWERED) {
            ALOGI("hci0 is powered with %02X:%02X:%02X:%02X:%02X:%02X; not changing it", info[5],
                  info[4], info[3], info[2], info[1], info[0]);
            close(fd);
            return 0;
        }
        ALOGI("hci0 has %02X:%02X:%02X:%02X:%02X:%02X; replacing it", info[5], info[4], info[3],
              info[2], info[1], info[0]);
    }

    /* 4. Set it. */
    s = mgmt_cmd(fd, MGMT_OP_SET_PUBLIC_ADDRESS, le, sizeof(le), NULL, 0);
    if (s == 0) {
        /* The kernel now powers hci0 on, reloads the firmware with the new address and
         * announces Index Added. Wait for that (max 10 s) so init can start Wi-Fi only
         * afterwards: this reload fails while the shared WCN3988 runs Wi-Fi. */
        int added = 0;
        struct timespec t0, t;
        clock_gettime(CLOCK_MONOTONIC, &t0);
        for (;;) {
            clock_gettime(CLOCK_MONOTONIC, &t);
            long left = 10000 - ((t.tv_sec - t0.tv_sec) * 1000 + (t.tv_nsec - t0.tv_nsec) / 1000000);
            if (left <= 0) break;
            struct pollfd p = {.fd = fd, .events = POLLIN};
            if (poll(&p, 1, (int)left) <= 0) break;
            uint8_t ev[512];
            ssize_t n = read(fd, ev, sizeof(ev));
            if (n < (ssize_t)sizeof(struct mgmt_hdr)) continue;
            struct mgmt_hdr* eh = (struct mgmt_hdr*)ev;
            if (eh->opcode == MGMT_EV_INDEX_ADDED && eh->index == kIndex) {
                added = 1;
                break;
            }
        }
        if (!added) ALOGE("hci0 did not come back within 10 s after the address change");
    }
    close(fd);
    if (s != 0) {
        ALOGE("Set Public Address %02X:%02X:%02X:%02X:%02X:%02X failed (status %d)", a[0], a[1],
              a[2], a[3], a[4], a[5], s);
        return 1;
    }
    ALOGI("hci0 address set to %02X:%02X:%02X:%02X:%02X:%02X (from serial %s)", a[0], a[1], a[2],
          a[3], a[4], a[5], serial);
    return 0;
}
