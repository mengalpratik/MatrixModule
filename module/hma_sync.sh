#!/system/bin/sh
# AlwaysStrong - HMA Hiding Backend & Sync Engine
#
# Bridges AlwaysStrong's WebUI ("Target apps" & "Apps to hide") with the
# Hide MyAppList (HMA) hiding architecture:
#   1. "Apps to hide" -> Blacklist Template (templates.blacklist.appList)
#   2. "Target apps"  -> HMA Managed Scope (scope[pkg] -> applies blacklist)
#
# Generates and synchronizes config.json for HMA Zygisk module and AlwaysStrong.

AS_CFG_ROOT="${AS_CFG_ROOT:-/data/adb/tricky_store}"
AS_DIR="$AS_CFG_ROOT/alwaysstrong"
AS_HIDDEN="$AS_DIR/hidden_apps"
AS_GRANTED="$AS_DIR/granted_apps"
AS_HMA_CONF="$AS_DIR/config.json"
TGT="${2:-$AS_CFG_ROOT/target.txt}"
_HMA_MODPATH="${0%/*}"
[ "$_HMA_MODPATH" = "$0" ] && _HMA_MODPATH="$PWD"
[ -f "$_HMA_MODPATH/as_store.sh" ] && . "$_HMA_MODPATH/as_store.sh"

# Default recommended apps to hide (root managers, su binaries, detectors)
DEFAULT_HIDDEN="
com.topjohnwu.magisk
io.github.vvb2060.magisk
io.github.huskydg.magisk
me.weishu.kernelsu
com.rifsxd.ksunext
com.sukisu.ultra
me.bmax.apatch
me.garfieldhan.apatch.next
org.lsposed.manager
com.solohsu.android.edxp.manager
org.meowcat.edxposed.manager
de.robv.android.xposed.installer
bin.mt.plus
bin.mt.plus.canary
com.termux
io.github.a13e300.ksuwebui
moe.shizuku.privileged.api
com.dergoogler.mmrl
com.dergoogler.mmrl.wx
com.originsu.manager
com.resukisu.resukisu
com.ntjmdja
catch_.me_.if_.you_.can_
org.frknkrc44.hma_oss
com.agy
"

# Curated UPI, banking, and financial apps that should always be scoped in HMA
# so root apps and managers are hidden from them via Zygisk hook.
DEFAULT_SCOPED_BANKING="
com.phonepe.app
com.popclub.android
net.one97.paytm
in.org.npci.upiapp
com.google.android.apps.nbu.paisa.user
com.sbi.lotusintouch
com.mgs.indusmobile
com.icicibank.mobile
com.axis.mobile
com.kotak.mobile
com.hdfcbank.android
com.bankofbaroda.mconnect
com.canarabank.mobility
com.unionbank.ecommerce.mobile.android
com.infrasofttech.indianbank
com.cub.corporatebanking
com.fampay.in
com.jupiter.money
money.jupiter
com.niyo.bharat
com.fi.money
com.paytmmall
in.mobikwik.android
com.freecharge.android
com.dreamplug.androidapp
indwin.c3.shareapp
com.navi.finance
com.payzapp
com.chqbook.android
com.zerodha.kite3
com.nextbillion.groww
com.angelmobile
"

# Map Android app UIDs (or multi-user UIDs) to package names via packages.list,
# falling back to `pm list packages -U` if packages.list is unavailable.
_map_uids_to_pkgs() {
    _uids="$1"
    [ -n "$_uids" ] || return 0
    _mapped=""
    if [ -r /data/system/packages.list ]; then
        _mapped=$(awk -v uids="$_uids" '
            BEGIN {
                n = split(uids, a, "\n")
                for (i = 1; i <= n; i++) if (a[i] != "") U[a[i]] = 1
            }
            $2 != "" && ($2 in U) { print $1 }
        ' /data/system/packages.list 2>/dev/null)
    fi
    if [ -z "$_mapped" ] && command -v pm >/dev/null 2>&1; then
        _mapped=$(pm list packages -U 2>/dev/null | awk -v uids="$_uids" '
            BEGIN {
                n = split(uids, a, "\n")
                for (i = 1; i <= n; i++) if (a[i] != "") U[a[i]] = 1
            }
            {
                pkg = $1; sub(/^package:/, "", pkg)
                uid = $2; sub(/^uid:/, "", uid)
                if (uid ~ /^[0-9]+$/) {
                    aid = uid % 100000
                    if (aid in U) print pkg
                }
            }
        ' 2>/dev/null)
    fi
    [ -n "$_mapped" ] && printf '%s\n' "$_mapped"
}

# Run a SQLite query against Magisk's policy DB using magisk --sqlite first,
# then sqlite3, then python3/python (with the path passed via argv).
_magisk_sql() {
    _db="$1"
    _q="$2"
    if [ "$_db" = "/data/adb/magisk.db" ] && command -v magisk >/dev/null 2>&1; then
        magisk --sqlite "$_q" 2>/dev/null && return 0
    fi
    if command -v sqlite3 >/dev/null 2>&1; then
        sqlite3 "$_db" "$_q" 2>/dev/null && return 0
    elif [ -x /system/bin/sqlite3 ]; then
        /system/bin/sqlite3 "$_db" "$_q" 2>/dev/null && return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        python3 -c 'import sqlite3,sys; con=sqlite3.connect(sys.argv[1]); print("\n".join("|".join("" if v is None else str(v) for v in r) for r in con.execute(sys.argv[2])))' "$_db" "$_q" 2>/dev/null && return 0
    elif command -v python >/dev/null 2>&1; then
        python -c 'import sqlite3,sys; con=sqlite3.connect(sys.argv[1]); print("\n".join("|".join("" if v is None else str(v) for v in r) for r in con.execute(sys.argv[2])))' "$_db" "$_q" 2>/dev/null && return 0
    fi
    return 1
}

# Extract granted app_ids (policy=2, non-expired) or legacy package names from magisk.db.
_get_magisk_granted_apps() {
    _now=$(date +%s 2>/dev/null || echo 0)
    case "$_now" in ''|*[!0-9]*) _now=0 ;; esac
    _all_uids=""
    _legacy_pkgs=""
    _queried_main=0
    for _db in /data/adb/magisk.db /data/adb/magisk/magisk.db; do
        [ -f "$_db" ] || continue
        if [ "$_db" = "/data/adb/magisk.db" ]; then
            _queried_main=1
        fi
        _raw=""
        _ok=0
        if _raw=$(_magisk_sql "$_db" "SELECT uid, until FROM policies WHERE policy=2;"); then
            _ok=1
        elif _raw=$(_magisk_sql "$_db" "SELECT uid FROM policies WHERE policy=2;"); then
            _ok=1
        elif _raw=$(_magisk_sql "$_db" "SELECT package_name FROM policies WHERE policy=2;"); then
            _ok=2
        fi
        [ "$_ok" = "0" ] && continue
        [ -n "$_raw" ] || continue
        if [ "$_ok" = "2" ]; then
            _lp=$(printf '%s\n' "$_raw" | sed -e 's/^package_name=//' -e 's/\r$//')
            _legacy_pkgs="${_legacy_pkgs}${_lp}
"
        else
            _u=$(printf '%s\n' "$_raw" | awk -F'|' -v now="$_now" '
                {
                    uid = ""; until = 0
                    for (i = 1; i <= NF; i++) {
                        f = $i; gsub(/\r/, "", f)
                        if (index(f, "uid=") == 1) uid = substr(f, 5)
                        else if (index(f, "until=") == 1) until = substr(f, 7)
                        else if (i == 1 && f ~ /^[0-9]+$/) uid = f
                        else if (i == 2 && f ~ /^[0-9]+$/) until = f
                    }
                    if (uid !~ /^[0-9]+$/) next
                    if (until !~ /^[0-9]+$/) until = 0
                    if (until > 0 && now > 0 && until <= now) next
                    aid = uid % 100000
                    if (aid >= 10000) print aid
                }
            ' | sort -u)
            [ -n "$_u" ] && _all_uids="${_all_uids}${_u}
"
        fi
    done
    # Also support Magisk setups where magisk --sqlite works even if DB file path differs.
    if [ "$_queried_main" = "0" ] && command -v magisk >/dev/null 2>&1; then
        _raw=""
        if _raw=$(magisk --sqlite "SELECT uid, until FROM policies WHERE policy=2;" 2>/dev/null) \
           || _raw=$(magisk --sqlite "SELECT uid FROM policies WHERE policy=2;" 2>/dev/null); then
            _u=$(printf '%s\n' "$_raw" | awk -F'|' -v now="$_now" '
                {
                    uid = ""; until = 0
                    for (i = 1; i <= NF; i++) {
                        f = $i; gsub(/\r/, "", f)
                        if (index(f, "uid=") == 1) uid = substr(f, 5)
                        else if (index(f, "until=") == 1) until = substr(f, 7)
                        else if (i == 1 && f ~ /^[0-9]+$/) uid = f
                        else if (i == 2 && f ~ /^[0-9]+$/) until = f
                    }
                    if (uid !~ /^[0-9]+$/) next
                    if (until !~ /^[0-9]+$/) until = 0
                    if (until > 0 && now > 0 && until <= now) next
                    aid = uid % 100000
                    if (aid >= 10000) print aid
                }
            ' | sort -u)
            [ -n "$_u" ] && _all_uids="${_all_uids}${_u}
"
        fi
    fi
    if [ -n "$_all_uids" ]; then
        _uniq_uids=$(printf '%s' "$_all_uids" | grep -E '^[0-9]+$' | sort -u)
        _map_uids_to_pkgs "$_uniq_uids"
    fi
    [ -n "$_legacy_pkgs" ] && printf '%s' "$_legacy_pkgs"
}

# Dynamic Root Grant Extractor (KernelSU, Magisk, APatch)
get_granted_root_apps() {
    {
        # 1. KernelSU allowlists & temp grants
        for f in /data/adb/ksu/.allowlist /data/adb/ksu/allowlist /data/adb/ksu/temp_grants.json; do
            [ -f "$f" ] || continue
            tr -s ' \t\r\n\0"' '\n' < "$f" 2>/dev/null
        done

        # 2. Magisk database policies (policy=2 is POLICY_ALLOW)
        _get_magisk_granted_apps

        # 3. APatch package_config CSV (pkg,exclude,allow,uid,to_uid,sctx) - only allow==1
        if [ -f /data/adb/ap/package_config ]; then
            awk -F',' '
                {
                    pkg = $1; allow = $3
                    gsub(/[ \t\r]/, "", pkg)
                    gsub(/[ \t\r]/, "", allow)
                    if (allow == "1" && pkg != "") print pkg
                }
            ' /data/adb/ap/package_config 2>/dev/null
        fi
        # Other APatch allowlist files (if present on forks)
        for f in /data/adb/ap/superkeys /data/adb/ap/.allowlist /data/adb/ap/allowlist; do
            [ -f "$f" ] || continue
            tr -s ' \t\r\n\0"' '\n' < "$f" 2>/dev/null
        done
    } | grep -E '^[a-zA-Z0-9_]+(\.[a-zA-Z0-9_]+)+$' | \
        grep -vE '^(u:r:|android$|system$|com\.android\.|com\.google\.android\.(gms|gsf|vending|packageinstaller))' | \
        sort -u
}

init_defaults() {
    mkdir -p "$AS_DIR" 2>/dev/null || :
    _granted=$(get_granted_root_apps 2>/dev/null)
    if [ -n "$_granted" ]; then
        echo "$_granted" > "$AS_GRANTED.$$.tmp" 2>/dev/null && mv -f "$AS_GRANTED.$$.tmp" "$AS_GRANTED" 2>/dev/null || :
    fi

    # Merge DEFAULT_HIDDEN + _granted + existing AS_HIDDEN
    {
        for p in $DEFAULT_HIDDEN; do
            [ -n "$p" ] && echo "$p"
        done
        [ -n "$_granted" ] && echo "$_granted"
        [ -f "$AS_HIDDEN" ] && cat "$AS_HIDDEN" 2>/dev/null
    } | sed 's/[[:space:]]//g' | grep -vE '^(#|$)' | sort -u > "$AS_HIDDEN.$$.tmp" 2>/dev/null && mv -f "$AS_HIDDEN.$$.tmp" "$AS_HIDDEN" 2>/dev/null || :
    chmod 600 "$AS_HIDDEN" 2>/dev/null || :
}

get_hidden() {
    [ -f "$AS_HIDDEN" ] && cat "$AS_HIDDEN" || { init_defaults && cat "$AS_HIDDEN" 2>/dev/null; }
}

sync_config() {
    target_file="${1:-$TGT}"
    mkdir -p "$AS_DIR" 2>/dev/null || :
    [ -f "$AS_HIDDEN" ] || init_defaults

    # Dynamic Root Database Scan: add only NEWLY granted apps when auto_hide=1
    if ! command -v as_on >/dev/null 2>&1 || as_on auto_hide; then
        _granted=$(get_granted_root_apps 2>/dev/null)
        _new_granted=""
        if [ -n "$_granted" ]; then
            if [ -f "$AS_GRANTED" ]; then
                _new_granted=$(printf '%s\n' "$_granted" | grep -Fxvf "$AS_GRANTED" 2>/dev/null || true)
            else
                _new_granted="$_granted"
            fi
            echo "$_granted" > "$AS_GRANTED.$$.tmp" 2>/dev/null && mv -f "$AS_GRANTED.$$.tmp" "$AS_GRANTED" 2>/dev/null || :
        fi

        if [ -n "$_new_granted" ]; then
            {
                printf '%s\n' "$_new_granted"
                [ -f "$AS_HIDDEN" ] && cat "$AS_HIDDEN" 2>/dev/null
            } | sed 's/[[:space:]]//g' | grep -vE '^(#|$)' | sort -u > "$AS_HIDDEN.$$.tmp" 2>/dev/null && mv -f "$AS_HIDDEN.$$.tmp" "$AS_HIDDEN" 2>/dev/null || :
            chmod 600 "$AS_HIDDEN" 2>/dev/null || :
        fi
    fi

    # Temporary files for awk input
    _tmp_hidden="$AS_DIR/.hma_hidden.$$.tmp"
    _tmp_target="$AS_DIR/.hma_target.$$.tmp"
    _tmp_json="$AS_DIR/.hma_config.$$.tmp"

    # Clean hidden apps list (valid Android package names only)
    if [ -f "$AS_HIDDEN" ]; then
        sed 's/[[:space:]]//g' "$AS_HIDDEN" 2>/dev/null | grep -E '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$' | sort -u > "$_tmp_hidden"
    else
        : > "$_tmp_hidden"
    fi

    # Clean target apps list (merge target.txt + DEFAULT_SCOPED_BANKING)
    {
        if [ -f "$target_file" ]; then
            sed 's/[[:space:]]//g' "$target_file" 2>/dev/null | grep -vE '^(#|\[|$)' | sed 's/[!?]*$//'
        fi
        for b in $DEFAULT_SCOPED_BANKING; do
            [ -n "$b" ] && echo "$b"
        done
    } | sed 's/[[:space:]]//g' | grep -E '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$' | sort -u > "$_tmp_target"

    # Generate HMA JsonConfig (with JSON string escaping)
    awk '
    function jesc(s) {
        gsub(/\\/, "\\\\", s)
        gsub(/"/, "\\\"", s)
        gsub(/\r/, "\\r", s)
        gsub(/\t/, "\\t", s)
        return s
    }
    BEGIN {
        h_cnt = 0;
        t_cnt = 0;
    }
    FNR == NR {
        if ($0 != "") {
            hidden[h_cnt++] = $0;
            is_hidden[$0] = 1;
        }
        next;
    }
    {
        if ($0 != "" && !is_hidden[$0]) targets[t_cnt++] = $0;
    }
    END {
        print "{";
        print "  \"configVersion\": 1,";
        print "  \"detailLog\": false,";
        print "  \"errorOnlyLog\": false,";
        print "  \"maxLogSize\": 512,";
        print "  \"forceMountData\": true,";
        print "  \"disableActivityLaunchProtection\": false,";
        print "  \"altAppDataIsolation\": true,";
        print "  \"altVoldAppDataIsolation\": true,";
        print "  \"skipSystemAppDataIsolation\": false,";
        print "  \"webViewProtection\": true,";
        print "  \"ignoreBrandProtections\": false,";
        print "  \"templates\": {";
        print "    \"blacklist\": {";
        print "      \"isWhitelist\": false,";
        printf "      \"appList\": [";
        for (i = 0; i < h_cnt; i++) {
            printf "%s\"%s\"", (i > 0 ? ", " : ""), jesc(hidden[i]);
        }
        print "]";
        print "    }";
        print "  },";
        print "  \"settingsTemplates\": {},";
        print "  \"disabledHooks\": [],";
        print "  \"scope\": {";
        for (i = 0; i < t_cnt; i++) {
            p = targets[i];
            print "    \"" jesc(p) "\": {";
            print "      \"useWhitelist\": false,";
            print "      \"excludeSystemApps\": true,";
            print "      \"applyTemplates\": [\"blacklist\"],";
            print "      \"applySettingTemplates\": [],";
            print "      \"extraTargetList\": [],";
            print "      \"interceptPackageInfo\": true,";
            print "      \"interceptPackageName\": true,";
            print "      \"interceptApplicationInfo\": true,";
            print "      \"interceptIntent\": true,";
            print "      \"interceptPermission\": true";
            printf "    }%s\n", (i < t_cnt - 1 ? "," : "");
        }
        print "  }";
        print "}";
    }' "$_tmp_hidden" "$_tmp_target" > "$_tmp_json" 2>/dev/null

    rm -f "$_tmp_hidden" "$_tmp_target" 2>/dev/null || :

    if [ -s "$_tmp_json" ]; then
        mv -f "$_tmp_json" "$AS_HMA_CONF" 2>/dev/null
        chmod 640 "$AS_HMA_CONF" 2>/dev/null || :

        # Do NOT forge status.json (workMode: 1): the HMA Zygisk service writes
        # the real runtime status itself, so writing a fake online status hides
        # crashes, sick mode, and unsupported ABIs.

        # Sync config.json only into MatrixModule-managed HMA directories
        # (never overwrite an unrelated standalone HMA installation's config).
        _synced_any=0
        for d in /data/misc/hide_my_applist_* /data/system/hide_my_applist_*; do
            if [ -d "$d" ] && { [ "$d" = "/data/misc/hide_my_applist_alwaysstrong" ] || [ -f "$d/.matrixmodule_managed" ]; }; then
                chown system:system "$d" 2>/dev/null || :
                chmod 770 "$d" 2>/dev/null || :
                cp -f "$AS_HMA_CONF" "$d/config.json" 2>/dev/null || :
                chown system:system "$d/config.json" 2>/dev/null || :
                chmod 660 "$d/config.json" 2>/dev/null || :
                _synced_any=1
            fi
        done
        # Ensure default MatrixModule HMA service directory exists
        if [ "$_synced_any" = "0" ]; then
            mkdir -p /data/misc/hide_my_applist_alwaysstrong 2>/dev/null || :
            touch /data/misc/hide_my_applist_alwaysstrong/.matrixmodule_managed 2>/dev/null || :
            chown system:system /data/misc/hide_my_applist_alwaysstrong 2>/dev/null || :
            chmod 770 /data/misc/hide_my_applist_alwaysstrong 2>/dev/null || :
            cp -f "$AS_HMA_CONF" /data/misc/hide_my_applist_alwaysstrong/config.json 2>/dev/null || :
            chown system:system /data/misc/hide_my_applist_alwaysstrong/config.json 2>/dev/null || :
            chmod 660 /data/misc/hide_my_applist_alwaysstrong/config.json 2>/dev/null || :
        fi
    else
        rm -f "$_tmp_json" 2>/dev/null || :
    fi

    # Trigger mount namespace isolation for active target apps
    isolate_mounts "$target_file"
}

# Mount Namespace Isolation for target apps (KernelSU / APatch / Magisk)
isolate_mounts() {
    target_file="${1:-$TGT}"
    [ -f "$target_file" ] || return 0

    _targets=$(sed 's/[[:space:]]//g' "$target_file" 2>/dev/null | grep -vE '^(#|\[|$)' | sed 's/[!?]*$//' | grep -E '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$' | sort -u)
    [ -n "$_targets" ] || return 0

    # Resolve nsenter (system binary first, then Magisk/KSU/APatch busybox applet).
    _ns_bb=""
    if command -v nsenter >/dev/null 2>&1; then
        _ns_cmd="nsenter"
    else
        _ns_cmd=""
        for _bb in /data/adb/magisk/busybox /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox \
                   /data/adb/modules/busybox-ndk/system/*/busybox; do
            if [ -x "$_bb" ] && "$_bb" --list 2>/dev/null | grep -qx 'nsenter'; then
                _ns_bb="$_bb"
                _ns_cmd="nsenter"
                break
            fi
        done
    fi
    [ -n "$_ns_cmd" ] || return 0

    _umount=$(command -v umount 2>/dev/null)
    [ -n "$_umount" ] || _umount="/system/bin/umount"

    # Refuse to run unless we can prove each target process has its own mount
    # namespace distinct from PID 1 — unmounting /data/adb in the global mount
    # namespace would break root and all modules system-wide.
    _init_ns=$(readlink /proc/1/ns/mnt 2>/dev/null)
    [ -n "$_init_ns" ] || return 0

    _root_mounts="/data/adb /data/adb/modules /data/adb/modules_update /debug_ramdisk /sbin"

    for pkg in $_targets; do
        # Never unmount root paths inside root managers, Termux, or root-granted apps.
        [ -f "$AS_HIDDEN" ] && grep -qxF "$pkg" "$AS_HIDDEN" 2>/dev/null && continue
        [ -f "$AS_GRANTED" ] && grep -qxF "$pkg" "$AS_GRANTED" 2>/dev/null && continue
        for pid in $(pidof "$pkg" 2>/dev/null); do
            case "$pid" in ''|*[!0-9]*) continue ;; esac
            [ -r "/proc/$pid/mountinfo" ] || continue
            _pid_ns=$(readlink "/proc/$pid/ns/mnt" 2>/dev/null)
            [ -n "$_pid_ns" ] && [ "$_pid_ns" != "$_init_ns" ] || continue
            if grep -qE "(/data/adb|/debug_ramdisk|magisk|kernelsu|apatch)" "/proc/$pid/mountinfo" 2>/dev/null; then
                for mnt in $_root_mounts; do
                    if awk -v m="$mnt" '$5==m {found=1; exit} END {exit !found}' "/proc/$pid/mountinfo" 2>/dev/null; then
                        if [ -n "$_ns_bb" ]; then
                            "$_ns_bb" nsenter -t "$pid" -m -- "$_umount" -l "$mnt" 2>/dev/null || :
                        else
                            nsenter -t "$pid" -m -- "$_umount" -l "$mnt" 2>/dev/null || :
                        fi
                    fi
                done
            fi
        done
    done
}

case "$1" in
    get_hidden|get)
        get_hidden
        ;;
    get_granted|granted)
        get_granted_root_apps
        ;;
    init_defaults|init)
        init_defaults
        ;;
    isolate)
        shift 2>/dev/null || :
        isolate_mounts "$@"
        ;;
    sync|"")
        shift 2>/dev/null || :
        sync_config "$@"
        ;;
    toggle_hidden|toggle)
        pkg="$2"
        [ -n "$pkg" ] || exit 0
        if ! printf '%s\n' "$pkg" | grep -qE '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$'; then
            echo "Invalid package name: $pkg" >&2
            exit 1
        fi
        mkdir -p "$AS_DIR" 2>/dev/null || :
        [ -f "$AS_HIDDEN" ] || init_defaults
        if grep -qxF "$pkg" "$AS_HIDDEN" 2>/dev/null; then
            grep -vxF "$pkg" "$AS_HIDDEN" 2>/dev/null > "$AS_HIDDEN.$$.tmp" || :
            mv -f "$AS_HIDDEN.$$.tmp" "$AS_HIDDEN" 2>/dev/null || :
        else
            echo "$pkg" >> "$AS_HIDDEN"
        fi
        chmod 600 "$AS_HIDDEN" 2>/dev/null || :
        sync_config "$3"
        ;;
    set_hidden|set)
        mkdir -p "$AS_DIR" 2>/dev/null || :
        grep -E '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$' > "$AS_HIDDEN.$$.tmp" || :
        mv -f "$AS_HIDDEN.$$.tmp" "$AS_HIDDEN" 2>/dev/null || :
        chmod 600 "$AS_HIDDEN" 2>/dev/null || :
        sync_config "$2"
        ;;
    *)
        echo "Usage: $0 {sync|isolate|get|set|toggle|init|granted}"
        exit 1
        ;;
esac
