#!/bin/bash
# wifi-watchdog: keep wlan0 connected to the router, and bring the host's
# tasks back after a router outage.
#
# Run every 2 minutes by wifi-watchdog.timer (as root).
#
# Router answering: reset the counters. If the router had been unreachable for
# RESTART_AFTER seconds or more, restart the services listed in RECOVERY_UNITS
# (user units of RECOVERY_USER) so their connections and tasks resume.
#
# Router not answering: on every check, ask NetworkManager to connect wlan0.
# This is what brings the link back once the access point accepts clients
# again. NetworkManager alone stopped retrying on Dec 9, so it can't be relied
# on. Escalation while the outage continues:
#   every RADIO_EVERY checks  -> radio off, then on
#   every DRIVER_EVERY checks -> reload the brcmfmac driver
#   REBOOT_AFTER checks       -> reboot, at most once per MIN_REBOOT_GAP seconds
#
# Per-host settings (SSID, RECOVERY_USER, RECOVERY_UNITS, ...) come from
# /etc/default/wifi-watchdog. Environment overrides exist for testing:
# CONF, ROUTER, LOG, STATE_DIR, DRY_RUN=1.

set -u

# Defaults. The config file overrides them.
ROUTER=${ROUTER:-10.0.0.1}
SSID=
RECOVERY_USER=
RECOVERY_UNITS=
RESTART_AFTER=300
RADIO_EVERY=5
DRIVER_EVERY=15
REBOOT_AFTER=60
MIN_REBOOT_GAP=21600
CONF=${CONF:-/etc/default/wifi-watchdog}
LOG=${LOG:-/var/log/wifi-watchdog.log}
STATE_DIR=${STATE_DIR:-/var/lib/wifi-watchdog}
DRY_RUN=${DRY_RUN:-0}

# shellcheck disable=SC1090
[ -f "$CONF" ] && . "$CONF"

STATE=$STATE_DIR/state
mkdir -p "$STATE_DIR"
fails=0
down_since=0
last_reboot=0
# shellcheck disable=SC1090
[ -f "$STATE" ] && . "$STATE"

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }

act() {
    log "action: $*"
    [ "$DRY_RUN" = 1 ] || "$@" >> "$LOG" 2>&1
}

save() {
    printf 'fails=%s\ndown_since=%s\nlast_reboot=%s\n' \
        "$fails" "$down_since" "$last_reboot" > "$STATE"
}

now=$(date +%s)

if ping -c 1 -W 3 "$ROUTER" >/dev/null 2>&1; then
    if [ "$down_since" -gt 0 ]; then
        down_for=$((now - down_since))
        log "router $ROUTER answering again after ${down_for}s ($fails failed checks)"
        if [ "$down_for" -ge "$RESTART_AFTER" ] && [ -n "$RECOVERY_UNITS" ]; then
            uid=$(id -u "$RECOVERY_USER")
            for unit in $RECOVERY_UNITS; do
                act runuser -u "$RECOVERY_USER" -- env XDG_RUNTIME_DIR="/run/user/$uid" \
                    systemctl --user restart "$unit"
            done
        fi
    fi
    fails=0
    down_since=0
    save
    exit 0
fi

fails=$((fails + 1))
[ "$down_since" -eq 0 ] && down_since=$now

visible=unknown
if [ -n "$SSID" ]; then
    if nmcli -t -f SSID device wifi list --rescan auto 2>/dev/null | grep -Fxq "$SSID"; then
        visible=yes
    else
        visible=no
    fi
fi
log "router $ROUTER not answering (check $fails, down $((now - down_since))s, SSID visible: $visible)"

# Every check while down: ask NetworkManager to connect. Harmless if the access
# point still refuses us; it reconnects as soon as the access point accepts.
act nmcli device connect wlan0

if [ $((fails % RADIO_EVERY)) -eq 0 ]; then
    act nmcli radio wifi off
    sleep 5
    act nmcli radio wifi on
fi

if [ $((fails % DRIVER_EVERY)) -eq 0 ]; then
    act modprobe -r brcmfmac_wcc brcmfmac
    sleep 3
    act modprobe brcmfmac
fi

if [ "$fails" -ge "$REBOOT_AFTER" ]; then
    if [ $((now - last_reboot)) -ge "$MIN_REBOOT_GAP" ]; then
        last_reboot=$now
        save
        act systemctl reboot
    else
        log "not rebooting: last watchdog reboot was $((now - last_reboot))s ago"
    fi
fi

save
