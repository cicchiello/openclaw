#!/bin/bash
# wifi-watchdog: bring wlan0 back when the router stops answering.
#
# Run every 2 minutes by wifi-watchdog.timer (as root). While ROUTER does not
# answer ping, it escalates:
#   check 2  -> nmcli device reconnect wlan0
#   check 4  -> nmcli radio wifi off, then on
#   check 6  -> reload the brcmfmac driver
#   check 10+ -> reboot, at most once per MIN_REBOOT_GAP seconds
# When the router answers again after an outage of RESTART_AFTER seconds or
# more, it restarts the OpenClaw gateway (user service) so Telegram polling
# and NFS-backed work resume without a manual reboot.
#
# Environment overrides (for testing): ROUTER, LOG, STATE_DIR, DRY_RUN=1.

set -u

ROUTER=${ROUTER:-10.0.0.1}
LOG=${LOG:-/var/log/wifi-watchdog.log}
STATE_DIR=${STATE_DIR:-/var/lib/wifi-watchdog}
STATE=$STATE_DIR/state
GW_USER=joe
GW_UID=1000
RESTART_AFTER=300
MIN_REBOOT_GAP=21600
DRY_RUN=${DRY_RUN:-0}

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
    if [ "$fails" -gt 0 ]; then
        log "router $ROUTER answering again after $fails failed checks"
    fi
    if [ "$down_since" -gt 0 ] && [ $((now - down_since)) -ge "$RESTART_AFTER" ]; then
        log "outage lasted $((now - down_since))s; restarting openclaw-gateway"
        act runuser -u "$GW_USER" -- env XDG_RUNTIME_DIR="/run/user/$GW_UID" \
            systemctl --user restart openclaw-gateway.service
    fi
    fails=0
    down_since=0
    save
    exit 0
fi

fails=$((fails + 1))
[ "$down_since" -eq 0 ] && down_since=$now
log "router $ROUTER not answering (check $fails)"

case $fails in
    2)
        act nmcli device reconnect wlan0
        ;;
    4)
        act nmcli radio wifi off
        sleep 5
        act nmcli radio wifi on
        ;;
    6)
        act modprobe -r brcmfmac_wcc brcmfmac
        sleep 3
        act modprobe brcmfmac
        ;;
esac

if [ "$fails" -ge 10 ]; then
    if [ $((now - last_reboot)) -ge "$MIN_REBOOT_GAP" ]; then
        last_reboot=$now
        save
        act systemctl reboot
    else
        log "not rebooting: last watchdog reboot was $((now - last_reboot))s ago"
    fi
fi

save
