# Incidents

## 2026-11-26/27: power loss, gateway down, daily reports missed

Found on 2026-12-02 when the daily Telegram reports had not arrived. The Pi was
reachable over SSH, but the OpenClaw gateway had not been running since the outage.

### Timeline

Times are local (EST). The Pi's clock was wrong at boot, so some timestamps below
are reconstructed. Sources are noted.

| When | What | Source |
|---|---|---|
| Nov 26 ~07:30 | Last gateway log entries (two model calls). Start of the morning power outage. | `gateway.log`; user recollection of outage |
| Nov 26 ~15:00 | Power restored (user recollection). No boot recorded in the current kernel log. | user recollection |
| Nov 26 ~19:30–20:00 | Power dropped again (user recollection). | user recollection |
| Nov 26 20:24 (wrong) | `who -b` boot record. Written while the clock was ~15 h behind. | `who -b` |
| Nov 27 11:37 | Actual kernel boot. | `dmesg -T`, `uptime` |
| Nov 27 11:40 | `crash-diag.sh` cron resumes. Its first post-boot entry is stamped 20:25 Nov 26 (bad clock). | `~/logs/network.log` |
| Nov 27 21:49 | Wi-Fi firmware timeout (`brcmf_proto_bcdc_query_dcmd ... status -110`). Power saving was enabled. | `dmesg -T` |
| Nov 27 onward | Gateway never starts after boot. NFS share not mounted, so the gateway's start check times out. The log forwarder's dependency fails at boot and is not retried. | `systemctl --user status`, `dmesg` |
| Dec 2 ~14:46 | User SSHs in. Gateway stuck in `start-pre` restart loop. | user session |
| Dec 2 14:56 | NFS share mounted manually. Gateway restarted; Telegram send succeeds at 14:57. | user session, `gateway.log` |
| Dec 2 16:30 | Reboot test. NFS automount, gateway, forwarder, Wi-Fi power save, and boot clock log all come up without intervention. | user session |

### What we found

- **Power loss.** Confirmed by `EXT4-fs ... orphan cleanup on readonly fs` at boot,
  which is an unclean shutdown. The SD card showed no I/O errors.
- **The gateway never restarted after the outage.** Confirmed. The NFS share is
  mounted with `nofail` and nothing retries it, so when the NAS wasn't ready at boot,
  the share stayed unmounted. The gateway's start check waits for `/mnt/openclaw` and
  then times out. The mount succeeded at 14:56 on Dec 2, so the NAS was reachable then.
- **The forwarder never started.** Confirmed. It is `BindsTo` the gateway, which does
  not start it, and nothing in the gateway's unit pulled it in (`Wants=` was missing).
- **Daily OpenClaw jobs were missed** because they run inside the gateway. The 02:30
  `analyze.sh` cron job also stopped logging. Its redirection `2>&1 >> log` sent
  stderr to cron's mail, not to the log, and the share it reads was unmounted.
- **Wrong clock at boot.** After the power loss, the clock started ~15 h behind until
  NTP corrected it, which makes boot timestamps unreliable. The Pi has an RTC device
  (`/dev/rtc0`), but we have not confirmed that it has a battery or that it held time
  through the outage. `hwclock` is not installed, so the check is in the kernel log.
- **Wi-Fi stall, probable contributor.** Firmware timeout at 21:49 on Nov 27, with Wi-Fi
  power saving enabled. Whether this stalled the Pi's network for any period is not yet
  confirmed (`~/logs/network.log` should show it).
- **Ruled out: a whole-system hang for 15 h.** The uptime and the boot time show one
  continuous boot since Nov 27 11:37. The 15-hour gap was the Pi being off, plus the
  clock error. The systemd hardware watchdog (`/dev/watchdog`, 1 min) is active, so it
  would catch a dead system but not a Wi-Fi stall.
- **Ruled out: NFS stalls during the outage.** No `nfs: server not responding` or hung
  task messages in the kernel log.

### Changes made on the Pi

- Wi-Fi power save disabled, persistently, via `/etc/NetworkManager/conf.d/wifi-powersave-off.conf`
  (`wifi.powersave = 2`).
- `/etc/fstab`: NFS line adds `x-systemd.automount`, so the share mounts on first access
  rather than at boot. `nofail` kept.
- Gateway drop-in `~/.config/systemd/user/openclaw-gateway.service.d/override.conf`:
  - `Wants=openclaw-log-forwarder.service`, so starting the gateway starts the forwarder.
  - Start check replaced: touches `/mnt/openclaw` to trigger the automount, then checks
    `findmnt -t nfs4`, so it waits for a real NFS mount, not just any mountpoint.
  - `TimeoutStartSec=90`, so the 60-second wait isn't cut short at 30 seconds.
- `boot-clock-log.service` (system unit): writes `date` and `timedatectl status` to
  `~/logs/boot-clock.log` after time sync at each boot.
- Cron: `analyze.sh` redirection fixed to `>> log 2>&1`. `wifi-link.log` lines now
  prefixed with `date`.
- `~/outage-2026-12/` on the Pi holds the saved kernel log, service status, and gateway
  log copy from this incident.

### Still open

- Confirm the RTC behavior. `/dev/rtc0` exists, but `hwclock` isn't installed. Run
  `dmesg -T | grep -iE 'rtc|hctosys'` on the Pi: a line saying the system clock was set
  from the RTC at boot means the RTC was used. Check whether the RTC has a battery.
  If it doesn't, the clock will be wrong after a power loss, so keep the boot-clock log.
- `crash-diag.bsh` ran `journalctl -k`, which returns nothing on this Pi (journald has
  no entries). The earlier paste showed that line active; the Pi copy is reported as
  commented out now. Not yet copied to the repo: confirm with `cat ~/bin/crash-diag.bsh`,
  then copy it to `etc/bin/crash-diag.bsh`.
- Review `~/logs/network.log` around Nov 27 21:49 to see whether the Pi lost network.
- Consider a network check that pings the router and recovers Wi-Fi (or reboots) after
  repeated failures. The systemd watchdog does not cover this case.
- Wired Ethernet: `eth0` exists but is unavailable. Wiring the Pi would remove the
  Wi-Fi failure mode.
- NFS mount option `soft`: a NAS outage can return I/O errors to writers, which could
  lose log lines or state. `hard` avoids that but blocks processes while the NAS is down.
  Decision pending.
- The gateway warned that it is binding to a non-loopback address. Check the bind and
  auth settings now that it is reachable on the LAN.
- Verify the daily reports arrive on schedule. The first scheduled job after the fix is
  at 05:00 Dec 3.
- Repo copies of the Pi-side configs (see below) are not yet committed.

### Repo copies of Pi-side configuration

| Repo path | Pi path |
|---|---|
| `etc/fstab` | `/etc/fstab` |
| `etc/systemd/user/openclaw-log-forwarder.service` | `~/.config/systemd/user/openclaw-log-forwarder.service` |
| `etc/systemd/user/openclaw-gateway.service.d/override.conf` | `~/.config/systemd/user/openclaw-gateway.service.d/override.conf` |
| `etc/systemd/system/boot-clock-log.service` | `/etc/systemd/system/boot-clock-log.service` |
| `etc/NetworkManager/conf.d/wifi-powersave-off.conf` | `/etc/NetworkManager/conf.d/wifi-powersave-off.conf` |
| `etc/cron/joe.crontab` | `crontab -l` for user joe |

The repo's `etc/fstab` and forwarder unit were stale before this incident. Both are now
updated to match the live Pi. `crash-diag.bsh` lives in `~/bin/` on the Pi and is not yet
copied to the repo; see the open items above.
