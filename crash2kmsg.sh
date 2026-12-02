#!/vendor/bin/sh
# Bring-up diagnostics: copy framework crash and watchdog lines to the kernel log, so
# they reach the serial console (Linux serial input is unusable, so logcat can't be
# read on the board). <3> = KERN_ERR, shown at the post-boot console level (4).
echo on > /proc/sys/kernel/printk_devkmsg
/system/bin/logcat -b crash -b system -v brief \
    AndroidRuntime:E DEBUG:F libc:F Watchdog:W '*:S' |
while read -r l; do
    echo "<3>crashlog: $l" > /dev/kmsg
done
