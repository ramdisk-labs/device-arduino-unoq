#!/system/bin/sh
# UNO Q UI keeper (vendor.unoq_ui, started from init.unoq.rc).
#
# 1. Density: keep the tablet layout (smallest width 600 dp: launcher taskbar with
#    hotseat + 3 nav buttons in one row) on whatever display is connected:
#    density = shortest side px * 160 / 600 (800x480 -> 128, 1024x600 -> 160,
#    1920x1080 -> 288). The USB-C hub's HDMI converter sometimes reports a
#    different EDID (e.g. a 1080p placeholder), so this is re-applied on every
#    display change.
# 2. Blank home screen: after the launcher (re)starts, its activity container
#    layer can stay hidden in SurfaceFlinger ("hidden by parent or layer flag")
#    while WM thinks it is shown, so only wallpaper + nav buttons appear. A
#    launcher restart does not help; an app-open -> HOME transition makes the
#    shell show the layer again. This is checked after boot, after display
#    changes, and every 30 s while the launcher is the top activity.
#
# Override for tuning without a rebuild: /data/vendor/unoq_ui/unoq_ui.sh (root-owned).

OVR=/data/vendor/unoq_ui/unoq_ui.sh
if [ "$0" != "$OVR" ] && [ -f "$OVR" ] && [ "$(stat -c %u "$OVR")" = 0 ]; then
    exec /system/bin/sh "$OVR"
fi

LAUNCHER=com.android.launcher3
log() { echo "unoq_ui: $*" > /dev/kmsg; }

set_density() {
    sz=$(wm size | sed -n 's/^Physical size: //p' | tail -n 1)
    w=${sz%x*}
    h=${sz#*x}
    case "$w$h" in ''|*[!0-9]*) log "no display size ($sz)"; return 1 ;; esac
    s=$w
    [ "$h" -lt "$s" ] && s=$h
    d=$(( s * 160 / 600 ))
    [ "$d" -lt 120 ] && d=120
    cur=$(settings get secure display_density_forced)   # stored override ("null" = none)
    [ "$cur" = "null" ] && cur=
    phys=$(wm density | sed -n 's/^Physical density: //p')
    if [ "$phys" = "$d" ]; then
        # displayconfig densityMapping already gives the right density: keep no override,
        # so nothing stale can survive into the next boot.
        if [ -n "$cur" ]; then
            wm density reset
            log "display ${w}x${h}: density $d from displayconfig (removed override $cur)"
        fi
    elif [ "$cur" != "$d" ]; then
        wm density "$d"
        log "display ${w}x${h}: density $d override (system $phys, was ${cur:-none})"
    fi
}

launcher_on_top() {
    dumpsys activity activities | grep -m 1 topResumedActivity | grep -q "$LAUNCHER/"
}

launcher_hidden() {
    dumpsys SurfaceFlinger | grep -A 1 "^  Layer \[[0-9]*\] $LAUNCHER/.*QuickstepLauncher#" \
        | grep -q "invisible reason=hidden by parent"
}

# Open Settings, then go HOME: the open/close transitions re-show the launcher layer.
resync_home() {
    am start -W -n com.android.settings/.Settings > /dev/null 2>&1
    sleep 4
    input keyevent HOME
    sleep 6
    if launcher_hidden; then log "home layer still hidden after resync"; else log "home screen re-shown"; fi
}

check_home() {
    launcher_on_top && launcher_hidden && resync_home
}

# Landscape-only panel + GPU UI defaults (idempotent, also restores them after a data wipe):
# never let an app rotate the panel (portrait apps are letterboxed), normal 1.0x animations,
# and no 60 Hz render cap (panels here run at e.g. 65.68 Hz).
set_ui_defaults() {
    cmd window user-rotation lock 0
    cmd window fixed-to-user-rotation enabled
    cmd window set-ignore-orientation-request true
    for k in window_animation_scale transition_animation_scale animator_duration_scale; do
        [ "$(settings get global $k)" = "1.0" ] || settings put global $k 1.0
    done
    # Gesture navigation (swipe up = Home, up+hold = Recents, side edges = Back); no 3-button bar.
    if ! cmd overlay list | grep -q '\[x\] com.android.internal.systemui.navbar.gestural'; then
        cmd overlay enable-exclusive --category com.android.internal.systemui.navbar.gestural
    fi
    settings put system min_refresh_rate Infinity
    settings put system peak_refresh_rate Infinity
    log "ui defaults: landscape locked, gesture nav, anim 1.0, full refresh rate"
}

while [ "$(getprop sys.boot_completed)" != 1 ]; do sleep 2; done
set_density
set_ui_defaults
sleep 15
set_density
sleep 10
check_home

last=$(cat /sys/class/drm/card0-DP-1/modes 2>/dev/null)
n=0
while true; do
    sleep 3
    n=$((n + 1))
    m=$(cat /sys/class/drm/card0-DP-1/modes 2>/dev/null)
    if [ "$m" != "$last" ]; then
        last=$m
        if [ -n "$m" ]; then
            sleep 6
            set_density
            sleep 8
            check_home
            n=0
        fi
    elif [ "$n" -ge 10 ]; then
        n=0
        check_home
    fi
done
