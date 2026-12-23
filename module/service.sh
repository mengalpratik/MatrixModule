#!/system/bin/sh
MODDIR="${0%/*}"
MODPATH="$MODDIR"
cd "$MODDIR" || exit 1

# Probe in a subshell first: under mksh / toybox sh the option is unknown and a
# bare `set +o standalone` is a fatal special-builtin error (see action.sh).
(set +o standalone) 2>/dev/null && set +o standalone
unset ASH_STANDALONE

[ -f "$MODDIR/common_func.sh" ] && . "$MODDIR/common_func.sh"
# Settings, state and logs: one directory, one key=value file (see as_store.sh).
[ -f "$MODDIR/as_store.sh" ] && . "$MODDIR/as_store.sh"
# A redirect into an unset $AS_LOGS would write to the filesystem root, so the
# path is pinned here even in the impossible case that the file is missing.
: "${AS_LOGS:=/data/adb/tricky_store/alwaysstrong/logs}"
mkdir -p "$AS_LOGS" 2>/dev/null

# Play Integrity engine adapter
# Which prop file the zygisk reads, and what its spoof flags are called, is all
# that differs between the two builds. engine.sh owns it; everything below is
# identical in both.
CONFIG_DIR=/data/adb/tricky_store
if [ -f "$MODDIR/engine.sh" ]; then
    . "$MODDIR/engine.sh"
else
    log -t "MatrixModule" "engine.sh missing - no fingerprint handling this boot"
    engine_autopif()       { return 1; }
    engine_install_pif()   { return 1; }
    engine_enforce_spoof() { return 0; }
    ENGINE=none
fi

# Attestation engine adapter (TEESimulator-RS | TrickyStoreOSS)
# build.sh overlays exactly one attest.sh; the daemon start/liveness below go
# through it. Fall back to the TEESimulator pattern if it is somehow missing.
if [ -f "$MODDIR/attest.sh" ]; then
    . "$MODDIR/attest.sh"
else
    attest_early() { return 1; }
    attest_start() { "$MODDIR/supervisor" "$MODDIR/daemon" "$MODDIR" & }
    attest_alive() { pidof TEESimulator >/dev/null 2>&1 || pidof daemon >/dev/null 2>&1; }
fi

# Engines that hijack keystore2 (TrickyStoreOSS) must start at the service stage,
# before sys.boot_completed - a late start misses the injection window and the
# daemon crash-loops with EBADF. Engines that don't (TEESimulator) return false
# here and are started after the boot-completed wait below.
#
# TrickyStoreOSS reads the verified-boot state when building the attestation
# rootOfTrust. The lock-state props are otherwise only asserted in the late
# block below (after boot_completed), so an early start could read the raw
# ORANGE/unlocked values. Pin the rootOfTrust-relevant props here first so the
# daemon reads green/locked; the late block re-asserts them for OEMs that reset
# them during boot.
if attest_early 2>/dev/null; then
    resetprop_if_diff ro.boot.verifiedbootstate green
    resetprop_if_diff vendor.boot.verifiedbootstate green
    resetprop_if_diff ro.boot.vbmeta.device_state locked
    resetprop_if_diff vendor.boot.vbmeta.device_state locked
    resetprop_if_diff ro.boot.flash.locked 1
    resetprop_if_diff ro.secureboot.lockstate locked
    resetprop_if_diff ro.boot.veritymode enforcing
    resetprop_if_diff vendor.boot.veritymode enforcing
    resetprop_if_diff sys.oem_unlock_allowed 0
    resetprop_if_diff ro.secure 1
    resetprop_if_diff ro.adb.secure 1
    resetprop_if_diff ro.debuggable 0
    resetprop_if_diff ro.force.debuggable 0
    resetprop_if_diff ro.build.type user
    resetprop_if_diff ro.build.tags release-keys
    for part in system vendor product system_ext odm; do
        resetprop_if_diff "ro.$part.build.type" user
        resetprop_if_diff "ro.$part.build.tags" release-keys
    done
    attest_start
fi

# Recovery mode guard
resetprop_if_match ro.boot.mode recovery unknown
resetprop_if_match ro.bootmode recovery unknown
resetprop_if_match ro.boot.bootmode recovery unknown
resetprop_if_match vendor.boot.mode recovery unknown
resetprop_if_match vendor.boot.bootmode recovery unknown

# SELinux enforcement
resetprop_if_diff ro.boot.selinux enforcing
if ! ${SKIPDELPROP:-false}; then
    delprop_if_exist ro.build.selinux 2>/dev/null || true
fi
if [ "$(toybox cat /sys/fs/selinux/enforce 2>/dev/null)" = "0" ]; then
    chmod 640 /sys/fs/selinux/enforce
    chmod 440 /sys/fs/selinux/policy
fi

# Late properties (after boot_completed) - required for some OEMs
{
until [ "$(getprop sys.boot_completed)" = "1" ]; do sleep 1; done

# Verified-boot / bootloader-lock fingerprint & Security props locking
resetprop_if_diff ro.secureboot.lockstate locked
resetprop_if_diff ro.boot.flash.locked 1
resetprop_if_diff ro.boot.realme.lockstate 1
resetprop_if_diff ro.boot.vbmeta.device_state locked
resetprop_if_diff vendor.boot.vbmeta.device_state locked
resetprop_if_diff ro.boot.verifiedbootstate green
resetprop_if_diff vendor.boot.verifiedbootstate green
resetprop_if_diff ro.boot.veritymode enforcing
resetprop_if_diff vendor.boot.veritymode enforcing
resetprop_if_diff sys.oem_unlock_allowed 0
resetprop_if_diff ro.boot.warranty_bit 0
resetprop_if_diff ro.warranty_bit 0
resetprop_if_diff ro.secure 1
resetprop_if_diff ro.debuggable 0
resetprop_if_diff ro.force.debuggable 0
resetprop_if_diff ro.adb.secure 1
resetprop_if_diff ro.build.type user
resetprop_if_diff ro.build.tags release-keys
for part in system vendor product system_ext odm; do
    resetprop_if_diff "ro.$part.build.type" user
    resetprop_if_diff "ro.$part.build.tags" release-keys
done
resetprop_if_diff service.adb.root 0
resetprop_if_diff ro.boot.vbmeta.invalidate_on_error yes

# LineageOS prop scrub (hide derivative-ROM markers from PI checks)
# Low-risk cosmetic strips (vendor name prefix, Aperture camera package list)
# run always - they don't affect any Settings UI. The riskier deletes that can
# break ROM features are gated behind the opt-in hide_rom_markers flag.
LV=$(getprop ro.product.vendor.name 2>/dev/null)
case "$LV" in
    lineage_*) resetprop -n ro.product.vendor.name "${LV#lineage_}" ;;
esac
for LP in vendor.camera.aux.packagelist persist.vendor.camera.privapp.list; do
    LCV=$(getprop "$LP" 2>/dev/null)
    case "$LCV" in
        *org.lineageos.aperture*)
            LCV=$(echo "$LCV" | sed -e 's/,org\.lineageos\.aperture//g' \
                                    -e 's/org\.lineageos\.aperture,//g' \
                                    -e 's/^org\.lineageos\.aperture$//')
            resetprop -n "$LP" "$LCV"
            ;;
    esac
done
# Lineage Health HAL: LineageOS Settings shows the "Fast charging" / charging
# control toggles only when init.svc.vendor.lineage_health reports "running";
# deleting the prop makes Settings believe the HAL is down and HIDES the whole
# toggle (reported on LineageOS - the fast-charging switch disappears). The
# "lineage" in the prop name is a PI tell, but PI doesn't read init.svc.*, so
# dropping it costs the user a real feature for no integrity gain. Preserve by
# default; only delete when the user opts into aggressive marker hiding. See
# issue 
#7.
#   Opt-in:  hide_rom_markers=1 in alwaysstrong/config
as_on hide_rom_markers && \
    resetprop --delete init.svc.vendor.lineage_health 2>/dev/null

# DenyList: add the Google Play stack (entries only; never enforcement)
# Runs after boot_completed so the packages are registered. denylist.sh is a
# no-op unless denylist_gms is on, the manager is Magisk, and enforcement is off.
[ -f "$MODDIR/denylist.sh" ] && sh "$MODDIR/denylist.sh" 2>/dev/null
}&

# Conflict re-scan on every boot
# A user can install a conflicting module AFTER they've installed AlwaysStrong
# (the install-time scan in customize.sh only fires once). Re-run the same
# disable-known-conflicts pass at every boot so a fresh install of e.g.
# playintegrityfix doesn't silently break our hooks.
if [ -x "$MODDIR/conflict_scan.sh" ]; then
    MODPATH="$MODDIR" sh "$MODDIR/conflict_scan.sh" >/dev/null 2>&1
    n=$?
    [ "$n" -gt 0 ] && log -t "MatrixModule" "disabled $n conflicting module(s) at boot"
fi

# Wait for boot, then start TEE simulator
while [ "$(getprop sys.boot_completed)" != "1" ]; do sleep 2; done

# Kill stale TEE / aswatcher processes from a previous service run. Two engines
# do NOT belong in this sweep because their live daemon was already started early
# (above) and killing it would drop a keystore2 injection that a post-boot restart
# can't cleanly recover:
#   - TrickyStoreOSS: its process names aren't listed here, so it's already safe.
#   - TEESimulator (JingMatrix, teesim): its daemon carries the name "TEESimulator"
#     (the same name the RS daemon uses), so the name-based kill would catch the
#     LIVE teesim daemon. Skip the "TEESimulator" name entirely when teesim is the
#     active engine; for the RS engine (started late, below) it's still stale-cleanup.
for proc in supervisor daemon aswatcher; do
  for pid in $(pidof "$proc" 2>/dev/null); do
    kill -9 "$pid" 2>/dev/null
  done
done
if [ "${ATTEST:-}" != teesim ]; then
  for pid in $(pidof TEESimulator 2>/dev/null); do kill -9 "$pid" 2>/dev/null; done
  for _pdir in /proc/[0-9]*; do
    _pid=${_pdir##*/}
    [ "$_pid" = "$$" ] || [ "$_pid" = "$PPID" ] && continue
    [ -r "$_pdir/cmdline" ] || continue
    _cmd=$({ tr '\0' ' ' < "$_pdir/cmdline"; } 2>/dev/null) || continue
    _arg0=${_cmd%% *}
    case "${_arg0##*/}" in
      TEESimulator|app_process|app_process64|app_process32)
        case "$_cmd" in
          *org.matrix.TEESimulator*|*"/TEESimulator "*|*"/TEESimulator"|TEESimulator|"TEESimulator "*)
            kill -9 "$_pid" 2>/dev/null || :
            ;;
        esac
        ;;
    esac
  done
fi

# (Re)start the active engine's daemon whenever it isn't alive - keyed on liveness,
# not on attest_early. A late engine (TEESimulator-RS) starts here for the first
# time; an early engine (teesim / TSOSS) that the sweep or a crash took down is
# revived immediately instead of waiting on the ~2 min watchdog.
if ! attest_alive 2>/dev/null; then
    attest_start
fi

# aswatcher native daemon (inotify target.txt + Xposed + conflict)
case "$(uname -m)" in
    aarch64)       AS_ABI=arm64-v8a ;;
    armv7*|armv8l) AS_ABI=armeabi-v7a ;;
    x86_64)        AS_ABI=x86_64 ;;
    i?86)          AS_ABI=x86 ;;
    *)             AS_ABI="" ;;
esac
AS_BIN="$MODDIR/bin/$AS_ABI/aswatcher"
if [ -x "$AS_BIN" ]; then
    {
        sleep 5
        "$AS_BIN" &
        log -t "MatrixModule" "aswatcher launched ($AS_ABI)"
    } &
fi

# Ensure HMA hiding configuration is in sync on boot
if [ -f "$MODDIR/hma_sync.sh" ]; then
    sh "$MODDIR/hma_sync.sh" sync >/dev/null 2>&1 &
fi

# Refresh HMA engine module.prop description after boot_completed.
# KernelSU/APatch also invoke /data/adb/boot-completed.d/hmaoss.sh,
# whereas Magisk only runs post-fs-data.d / service.d (never boot-completed.d).
_hma_mod=/data/adb/modules/matrixmodule_hiding_engine
if [ -f "$_hma_mod/update_desc.sh" ]; then
    {
        if [ ! -f "$_hma_mod/disable" ]; then
            _try=1
            while [ "$_try" -le 15 ]; do
                _sf_found=0
                for _sf in /data/misc/hide_my_applist_*/status.json; do
                    [ -s "$_sf" ] && { _sf_found=1; break; }
                done
                [ "$_sf_found" = "1" ] && break
                sleep 1
                _try=$((_try + 1))
            done
        fi
        sh "$_hma_mod/update_desc.sh" >/dev/null 2>&1 || :
    } &
fi


# Anti-detection hardening (each opt-out via a no_* flag)
# Runs after the TEE/aswatcher daemons are up. All three degrade quietly if
# their prerequisites are missing (no pif yet, SELinux blocks /proc writes).
{
    sleep 8   # let supervisor/daemon/aswatcher come up first

    # Unify product & partition properties with spoofed fingerprint if enabled
    if as_on prop_unify && [ -x "$MODDIR/prop_unify.sh" ]; then
        sh "$MODDIR/prop_unify.sh" 2>&1 | log -t "MatrixModule-unify"
    fi

    # Suppress our log tags + scrub ANR/tombstone traces (self-daemonizes).
    if as_on logcat_cleanup && [ -f "$MODDIR/logcat_cleanup.sh" ]; then
        MODPATH="$MODDIR" sh "$MODDIR/logcat_cleanup.sh" >/dev/null 2>&1 &
    fi
} &

# VBMeta digest (deferred, bounded)
# After a bootloader unlock ro.boot.vbmeta.digest reads 0000..., which boot-hash
# detectors flag. Resolve a valid 64-hex digest with a priority chain (the idea
# borrowed from Specter's boot-hash resolver - minus its random fallback, which
# fails any baseline check and can't be reproduced):
#   1. a valid non-zero value the bootloader already reports -> keep it (real).
#   2. our cached value (state key 'boot_hash') -> stable across boots, and skips
#      re-reading the partition (that read can stall early boot on some Xiaomis).
#   3. sha256 of the vbmeta partition -> deterministic from THIS device, so it is
#      stable every boot; computed once, then cached.
{
sleep 60
_valid_hash() {   # 64 hex chars, not all zero
    case "$1" in ''|*[!0-9a-fA-F]*) return 1 ;; esac
    [ "${#1}" -eq 64 ] || return 1
    case "$1" in *[!0]*) return 0 ;; *) return 1 ;; esac
}
_cur=$(resetprop ro.boot.vbmeta.digest 2>/dev/null | tr 'A-F' 'a-f' | tr -d ' \t\r\n')
if ! _valid_hash "$_cur"; then
    _bh=""
    if command -v st_get >/dev/null 2>&1; then
        _cached=$(st_get boot_hash | tr 'A-F' 'a-f' | tr -d ' \t\r\n')
        _valid_hash "$_cached" && _bh="$_cached"
    fi
    if [ -z "$_bh" ]; then
        for p in /dev/block/by-name/vbmeta /dev/block/by-name/vbmeta_a /dev/block/bootdevice/by-name/vbmeta; do
            [ -e "$p" ] && VBMETA_BLK="$p" && break
        done
        if [ -n "$VBMETA_BLK" ]; then
            _calc=$(dd if="$VBMETA_BLK" bs=4096 count=16 2>/dev/null | sha256sum 2>/dev/null | cut -d' ' -f1 | tr -d ' \t\r\n')
            _valid_hash "$_calc" && _bh="$_calc"
        fi
    fi
    if _valid_hash "$_bh"; then
        command -v st_set >/dev/null 2>&1 && st_set boot_hash "$_bh"
        resetprop -n ro.boot.vbmeta.digest "$_bh"
        log -t "MatrixModule" "VBMeta digest set: $(printf '%s' "$_bh" | cut -c1-16)... (resolved)"
        # The digest is the TEESimulator verifiedBootHash override. The daemon
        # harvested before this resolved, so push a fresh config/override now
        # instead of waiting for the hourly tick (no-op on the other engines).
        [ "$ATTEST" = teesim ] && command -v teesim_gen_config >/dev/null 2>&1 && teesim_gen_config
    fi
fi
}&



# TEESimulator + aswatcher watchdog (with IPC & socket responsiveness check)
attest_responsive() {
    if ! attest_alive 2>/dev/null; then
        return 1
    fi
    # Check if daemon process is a zombie (Z) or stuck in uninterruptible disk sleep (D)
    for p in $(pidof TEESimulator TrickyStoreOSS daemon supervisor 2>/dev/null); do
        if [ -d "/proc/$p" ]; then
            _state=$(awk '{print $3}' "/proc/$p/stat" 2>/dev/null)
            if [ "$_state" = "Z" ] || [ "$_state" = "D" ]; then
                return 1
            fi
        fi
    done
    # Verify IPC / socket responsiveness if socket exists on disk
    for sock in /data/adb/teesim/admin.sock /data/adb/tricky_store/admin.sock /data/adb/teesim/teesim.sock; do
        if [ -e "$sock" ]; then
            _inode=$(ls -i "$sock" 2>/dev/null | awk '{print $1}')
            if [ -n "$_inode" ] && ! grep -q "$_inode" /proc/net/unix 2>/dev/null; then
                rm -f "$sock" 2>/dev/null
                return 1
            fi
        fi
    done
    return 0
}

{
    while true; do
        sleep 120
        if ! attest_responsive; then
            log -t "MatrixModule" "attestation daemon died or hung (IPC unresponsive), restarting..."
            for proc in TEESimulator TrickyStoreOSS daemon supervisor; do
                for pid in $(pidof "$proc" 2>/dev/null); do kill -9 "$pid" 2>/dev/null; done
            done
            attest_start
        fi
        if [ -x "$AS_BIN" ] && ! pidof aswatcher >/dev/null 2>&1; then
            log -t "MatrixModule" "aswatcher died, restarting..."
            "$AS_BIN" &
        fi
        # Periodic root mount isolation pass for target apps
        [ -f "$MODDIR/hma_sync.sh" ] && sh "$MODDIR/hma_sync.sh" isolate >/dev/null 2>&1 || :
    done
}&

# First-boot auto-action (once per install) with Fast Retry Loop
# One automatic press of [Action] on the FIRST boot after install, so a fresh
# install lands STRONG without the user ever opening the WebUI.
# If network delay prevents online keybox/fingerprint sync, a fast retry loop
# (30s, 60s, 120s) executes until online sync succeeds instead of waiting 1 hour.
if [ ! -f "$MODDIR/.bootstrapped" ]; then
{
    sleep 5
    BB=""
    for bb in /data/adb/magisk/busybox /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox \
              /data/adb/modules/busybox-ndk/system/*/busybox; do
        [ -x "$bb" ] && BB="$bb" && break
    done

    run_action() {
        if [ -n "$BB" ]; then
            AS_FAST=1 "$BB" sh "$MODDIR/action.sh" >"$AS_LOGS/action-boot.log" 2>&1
        else
            AS_FAST=1 sh "$MODDIR/action.sh" >"$AS_LOGS/action-boot.log" 2>&1
        fi
        return $?
    }

    is_online_synced() {
        [ -s "$CONFIG_DIR/keybox.xml" ] || return 1
        _src=$(st_get kb_source 2>/dev/null)
        [ -n "$_src" ] || return 1
        [ "${ENGINE:-none}" = "none" ] && return 0
        for pf in "$MODDIR/custom.pif.prop" "$MODDIR/pif.prop" "$CONFIG_DIR/pif.prop"; do
            [ -s "$pf" ] && grep -q '^FINGERPRINT=' "$pf" && return 0
        done
        return 1
    }

    log -t "MatrixModule-boot" "first boot: running initial Action"
    run_action

    # Fast retry loop: if network delay prevented online sync, retry at 30s, 60s, 120s
    if ! is_online_synced; then
        for retry_delay in 30 60 120; do
            log -t "MatrixModule-boot" "first boot: online sync pending, retrying in ${retry_delay}s..."
            sleep "$retry_delay"
            run_action
            if is_online_synced; then
                log -t "MatrixModule-boot" "first boot: online sync successful after ${retry_delay}s"
                break
            fi
        done
    fi

    touch "$MODDIR/.bootstrapped"
    log -t "MatrixModule-boot" "first boot: Action done"
}&
fi

# Lite + standalone PIF: re-sync shortly after every boot
# Separate from the first-boot Action above and NOT one-shot: a standalone
# PlayIntegrityFork/Fix re-runs its own autopif on every boot and resets the
# spoof flags to weak defaults (Fork: spoofVendingFinger 1 -> 0), which would
# drop the Lite verdict after a plain reboot. Once its boot autopif has had time
# to land, mirror its fingerprint into the attested identity and re-assert the
# STRONG flags. No-op on the other lines and when no PIF is installed; the hourly
# loop keeps it in sync from there.
if grep -q '^ENGINE=none' "$MODDIR/engine.sh" 2>/dev/null; then
    { sleep 90; sh "$MODDIR/lite_pif_sync.sh" 2>&1 | log -t "MatrixModule-boot"; } &
fi

# Hourly refresh (fingerprint + keybox, each toggle-able from WebUI)
# The WebUI writes the switches into alwaysstrong/config:
#   auto_fp=0      -> skip the fingerprint refresh
#   custom_pif=1   -> user imported a pif; never fetch over it
#   auto_keybox=0  -> skip the keybox fetch
# Keybox-only restarts PI when it actually changed (exit 0); fingerprint
# updates are picked up naturally on the next PI invocation, so we don't
# kick running banking apps for cosmetic refreshes.
{
    export MODPATH="$MODDIR"
    # Interval is user-configurable from the WebUI. Default 1h, floor 60s so a
    # misconfigured 0/-1/garbage can't busy-spin the loop (as_int clamps).
    #
    # The wait is counted in slices rather than slept in one go: `sleep "$(as_int
    # interval_sec)"` read the setting once, at the START of the wait, so turning
    # 60 minutes into 1 still sat out the rest of the hour and the new interval
    # looked like it had been ignored. A slice is at most 60s - the shortest
    # interval that can be set - so a change is picked up within a minute, and
    # the time already waited counts towards the new interval, which makes a
    # shortened one fire at once.
    #
    # The interval is read once, when the wait starts - and the wait is dropped
    # the moment it changes, because whoever writes the setting tells us
    # (as_store.sh's as_notify -> CONT). It is the way nginx handles a changed
    # config: the daemon does not watch the file, `nginx -s reload` tells it.
    # Nothing is polled here, so an idle hour costs exactly one wakeup, as it
    # did before any of this.
    #
    # The sleep runs in the background and is waited on: a shell only runs a
    # trap once the foreground child is done, so a plain `sleep 3600` would
    # swallow the signal for the rest of the hour - the very thing being fixed.
    #
    # A config edited by hand sends no signal; `sh as_store.sh reload` does, and
    # without it the change lands on the next cycle.
    RESET=0
    # In a background block $$ is the PARENT shell's pid and `sh -c 'echo $PPID'`
    # answers for whichever shell the command substitution forked - both name the
    # wrong process, and the signal then goes to a shell with no trap for it. The
    # first field of /proc/self/stat is read by a builtin in THIS process.
    read LOOP_PID _ < /proc/self/stat 2>/dev/null || LOOP_PID=$$
    # the pid plus its start time (a pid on its own is not an identity, the
    # system reuses them), kept as one line in the state file rather than a file
    # of its own
    st_set refresh "$LOOP_PID $(_proc_start "$LOOP_PID")"
    # CONT rather than USR1: should the stored pid ever name something else, the
    # default action for CONT is to carry on, while USR1 terminates.
    #
    # RESET is set only when there IS a wait to interrupt. A signal that arrives
    # while the refresh itself is running has nothing to cancel - the next wait
    # reads the new interval by itself - and leaving the flag set would have made
    # that wait end in a `continue`, silently skipping one whole cycle.
    trap '[ -n "$SLEEP_PID" ] && { RESET=1; kill "$SLEEP_PID" 2>/dev/null; }' CONT
    while true; do
        sleep "$(as_int interval_sec 60)" &
        SLEEP_PID=$!
        wait "$SLEEP_PID" 2>/dev/null
        SLEEP_PID=""
        if [ "$RESET" = 1 ]; then
            RESET=0          # interval changed: drop this wait, start the new one now
            continue
        fi

        # If custom_pif=1 was left set without a custom.pif.prop file, clear it and restore auto_fp=1
        if as_on custom_pif && [ ! -s "$CONFIG_DIR/custom.pif.prop" ]; then
            as_set custom_pif 0
            if ! as_on auto_fp; then
                log -t "MatrixModule-hourly" "custom.pif.prop missing: restoring auto_fp=1"
                as_set auto_fp 1
            fi
        fi
        if ! as_on custom_pif && as_on auto_fp && [ "${ENGINE:-none}" != "none" ]; then
            FP_DONE=0
            if [ -x "$MODDIR/pif_native_fetch.sh" ]; then
                sh "$MODDIR/pif_native_fetch.sh" >"$AS_LOGS/autopif.log" 2>&1 && FP_DONE=1
                cat "$AS_LOGS/autopif.log" 2>/dev/null | log -t "MatrixModule-hourly"
            fi
            if [ "$FP_DONE" = 0 ]; then
                engine_autopif 2>&1 | log -t "MatrixModule-hourly"
            fi
            [ -f "$MODDIR/sync_patch.sh" ] && sh "$MODDIR/sync_patch.sh" 2>&1 | log -t "MatrixModule-hourly"
            if as_on prop_unify && [ -x "$MODDIR/prop_unify.sh" ]; then
                sh "$MODDIR/prop_unify.sh" 2>&1 | log -t "MatrixModule-hourly"
            fi
            # upstream's fetcher resets these to a WEAK config (Fork's
            # migrate.sh writes spoofProvider=1 / spoofVendingFinger=0), which
            # would silently drop the verdict an hour after boot.
            engine_enforce_spoof
        elif [ "${ENGINE:-none}" = "none" ] && as_on auto_fp; then
            # Lite line: no bundled engine to autopif, but if the user runs their
            # own standalone PlayIntegrityFork, mirror its fingerprint into the
            # attested identity and re-assert the STRONG spoof flags it keeps
            # resetting (spoofVendingFinger 1 -> 0). No-op with no PIF present.
            sh "$MODDIR/lite_pif_sync.sh" 2>&1 | log -t "MatrixModule-hourly"
        fi
        if ! as_on custom_keybox && as_on auto_keybox && [ -x "$MODDIR/keybox_fetch.sh" ]; then
            kbout=$(sh "$MODDIR/keybox_fetch.sh" 2>&1)
            kbrc=$?
            [ -n "$kbout" ] && echo "$kbout" | log -t "MatrixModule-hourly"
            if [ "$kbrc" = "0" ]; then
                log -t "MatrixModule-hourly" "keybox updated, restarting PI"
                as_killpi
            fi
        fi
        # Status - independent of toggles; cheap GET, idempotent module.prop write
        if [ -x "$MODDIR/status_fetch.sh" ]; then
            sh "$MODDIR/status_fetch.sh" 2>&1 | log -t "MatrixModule-hourly"
        fi
        # TEESimulator (JingMatrix) only: keep its config.json target list in sync
        # with target.txt so a newly installed app is attested without a reboot.
        # No-op / undefined on the other engines.
        command -v teesim_gen_config >/dev/null 2>&1 && teesim_gen_config
        [ -f "$MODDIR/hma_sync.sh" ] && sh "$MODDIR/hma_sync.sh" sync >/dev/null 2>&1 || :
        if as_on auto_hma_update 2>/dev/null || [ ! -f "$AS_CONF" ]; then
            [ -f "$MODDIR/hma_update.sh" ] && sh "$MODDIR/hma_update.sh" auto >/dev/null 2>&1 || :
        fi
    done
}&
