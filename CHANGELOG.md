# MatrixModule changelog

## v1.0.4


- Magisk magisk.db auto-hide fix: query via magisk --sqlite first (with sqlite3/python3 fallback), map modern uid/until policies (skipping expired grants and system UIDs, normalizing multi-user UIDs) via packages.list or pm list packages -U, and keep legacy package_name fallback.
- APatch package_config CSV fix: extract only allow==1 entries so excluded non-root banking apps stay in HMA scope.
- Mount namespace isolation hardening (hma_sync.sh): add Magisk/KSU/APatch busybox nsenter fallback, resolved umount path, numeric PID and readable mountinfo checks, skip hidden/granted root apps, and use PID-scoped atomic temp files.
- Magisk boot-completed.d gap fix (service.sh): refresh matrixmodule_hiding_engine/module.prop via update_desc.sh after sys.boot_completed=1.
- Atomic HMA sub-module deployment (customize.sh) via staging directory + mv -f, plus explicit chmod/chcon u:object_r:system_lib_file:s0 on main module zygisk/ (customize.sh and post-fs-data.sh).
- Surgical Magisk DenyList tracking & cleanup (denylist.sh + uninstall.sh): record only newly added pkg|proc pairs in alwaysstrong/state (denylist_added=) and remove only those on uninstall.
- Magisk built-in Zygisk + Enforce DenyList ON + GMS denied conflict warnings across customize.sh, action.sh, and the WebUI health card.
- Hardened MAGISK_VER_CODE parsing in common_func.sh and added recommended Magisk setup note in README.md.

**Bundled in every build of this release**
- Play Integrity: PlayIntegrityFork `v19` (Fork builds) · PlayIntegrityFix inject-s `v4.9-inject-s` (inject builds)
- Keystore: TEESimulator-RS `v6.0.1-307`
- Not sure which file to grab? See **Which build to download** in the README.

## v1.0.3


- Fixed 12 comment-swallowed shell lines across installer, boot, Action, keybox, PIF, and Lite sync scripts (including HMA deployment in customize.sh).
- Hardened HMA isolation: mount-namespace guard in hma_sync.sh, removed fake status.json write, added package validation and JSON escaping, scoped managed directories with 770/660 permissions, and targeted uninstall cleanup.
- Security & HTTPS hardening: blocked HTTPS->HTTP downgrade in asfetch, removed --no-check-certificate from common_func.sh and pif_native_fetch.sh, switched default Evoker probe URL to HTTPS, and replaced broad pkill -9 -f calls with targeted /proc/<pid>/cmdline matching.
- Reliability fixes across as_store.sh, prop_unify.sh, patch_resolve.sh, widevine_l1.sh, teesim.sh, import_pif.sh, hma_update.sh, keybox_fetch.sh, action.sh, beta_pif.sh, collect_logs.sh, logcat_cleanup.sh, and fork/inject engine.sh.
- Rebuilt all committed asfetch and aswatcher native prebuilts via CI (NDK r27c) with 16KB ELF segment alignment (0x4000), release overflow checks, strict HTTP parsing, repeatable --set in enforce-spoof, and permissions-preserving xposed_scan.
- WebUI updates: Pixel 11 BETA_MODELS, safer pifClear/kbProvPills/pifPoll flows, cmdline-verified daemon health check, missing English i18n keys, unified _lastS cache, and updated UPI ID (pratikmengal@ptaxis) with new QR code.
- Verified live on Android 16 (KernelSU-Next, fork + tee).

**Bundled in every build of this release**
- Play Integrity: PlayIntegrityFork `v19` (Fork builds) · PlayIntegrityFix inject-s `v4.9-inject-s` (inject builds)
- Keystore: TEESimulator-RS `v6.0.1-307`
- Not sure which file to grab? See **Which build to download** in the README.

## v1.0.1

Maintenance and stability release introducing keybox provider controls, SELinux enforcement for the headless hiding engine, and packaging reliability improvements.

**What's Changed**
- **Dynamic Keybox Provider Selector**:
  - Added WebUI provider pills allowing instant switching between **Auto** (Evoker primary with Yurikey mirror failover), **Evoker** (direct HTTPS), and **Yurikey** (GitHub Raw Base64 XML mirror).
  - Added CLI provider argument parsing (`auto`, `evoker`, `yurikey`, `custom`) and `force` reload toggle in `keybox_fetch.sh`.
  - Added persistent configuration keys (`keybox_provider`, `custom_keybox_url`) in `as_store.sh`.
- **HMA Hiding Engine SELinux Context Safeguard**:
  - Enforced strict SELinux contexts (`u:object_r:system_file:s0` and `u:object_r:system_lib_file:s0`) for `/data/adb/modules/matrixmodule_hiding_engine` and `/data/adb/modules/hma_oss_zygisk` in `post-fs-data.sh`, `customize.sh`, and `hma_update.sh` before Zygote forks.
  - Fixes potential bootloops and crashes on aggressive SELinux enforcing ROMs.
- **Sub-Module Collision Prevention**:
  - Renamed internal HMA sub-module descriptor `module.prop` to `module.prop.engine` during packaging to avoid Magisk / KernelSU manager collision or double-counting.
- **Progressive Diagnostics Enhancements**:
  - Action button (`action.sh`) diagnostics now prominently display the currently active keybox provider source.
- **Distribution Packages**:
  - `MatrixModule-v1.0.1.zip` (Default: PlayIntegrityFork v19 + TEESimulator-RS)
  - `MatrixModule-v1.0.1-inject.zip` (PlayIntegrityFix inject-s fallback)
  - `MatrixModule-v1.0.1-nopif.zip` (Lite variant for custom PIF setups)

### Support & Donation
- **Buy Me a Coffee**: [buymeacoffee.com/pratikmengal](https://buymeacoffee.com/pratikmengal)
- **UPI ID**: `pratikmengal@ptaxis`
- **Author**: Pratik Mengal ([@mengalpratik](https://github.com/mengalpratik))

## v1.0.0

Initial official release of **MatrixModule** — the all-in-one, zero-hassle Root Cloaking & Hardware Attestation Suite for Android 10–16 (KernelSU, APatch, and Magisk).

**Core Highlights**
- **Dynamic Root-Grant Database Auto-Scanner (Zero-Config Auto-Hide)**:
  - Automated scanner (`get_granted_root_apps`) querying KernelSU (`.allowlist`, `temp_grants.json`), Magisk (`magisk.db` via sqlite3/python), and APatch (`package_config`, `superkeys`) to detect user-approved root applications on the fly.
  - Automatic deduplication and merge of dynamic root grants with `DEFAULT_HIDDEN` into `$AS_HIDDEN` and HMA JsonConfig blacklist `appList`. Any app granted root is automatically masked from target apps.
- **Offline Day-1 STRONG Attestation**:
  - Bundled, unrevoked 4.9 KB ECDSA hardware keybox seeded directly into `module/keybox.xml`.
  - Guarantees immediate `MEETS_STRONG_INTEGRITY` passing out of the box on first boot without requiring internet connection.
- **Multi-Mirror Failover Keybox Engine**:
  - Primary direct HTTPS endpoint (`https://evoker.qzz.io/key`) eliminating Cloudflare 301 redirect hangs.
  - Secondary live failover mirror (`https://raw.githubusercontent.com/Yurii0307/yurikey/main/key`) for 100% keybox redundancy.
  - Strict 15s connect timeout and redirect-following across all fetch engines (`asfetch`, `bb`, `curl`, `wget`).
- **Autonomous Self-Healing & Deep Pre-Flight Cleanup**:
  - Recursive residual cleanup wiping legacy folders (`/data/adb/cleverestricky`, `/data/adb/matrix_module`, `/data/adb/teesim`), stale FIFO pipes (`.native_runtime.pipe.*`), sockets (`admin.sock`), and orphaned PID files on install and boot.
  - Unconditional orphan `update` flag deletion at the end of installation preventing bogus KernelSU update badges.
  - Prominent visual warning printed at install time if Zygisk Next (`zygisksu`) is missing or disabled on KernelSU.
- **KernelSU / APatch Mount Namespace Isolation & Strict Prop Locking**:
  - Direct namespace unmounting (`nsenter -t $pid -m`) unmounting `/data/adb` and root modules from target app namespaces.
  - Comprehensive bootloader and tamper locking system properties: `ro.debuggable=0`, `ro.force.debuggable=0`, `ro.secure=1`, `ro.adb.secure=1`, `ro.build.type=user`, `ro.build.tags=release-keys`, `sys.oem_unlock_allowed=0`, `ro.boot.vbmeta.device_state=locked`, `ro.boot.verifiedbootstate=green`.
- **Zero-APK Headless App Isolation (HMA-OSS Integration)**:
  - Direct Zygote/PMS hooking without requiring any companion APK installation on device.
  - Full App Data Isolation (`altAppDataIsolation`, `altVoldAppDataIsolation`, `forceMountData`) and real-time `status.json` sync.
- **Action Button Progressive Visual Diagnostics**:
  - 1-tap live progressive 5-point terminal diagnostic output rendering Keybox Status (Evoker/Yurikey/Built-in), Fingerprint Synced date, Zygisk Host liveness, HMA Root Hiding counts, and STRONG Ready integrity verdict.
- **Pitch-Black Cyber WebUI & Native Rust Watcher**:
  - AMOLED battery-saving theme (`#000000` / `#00ff66`) with live system health card, granular fingerprint import, and 15 language translations.
  - Inotify event-driven Rust package watcher (`aswatcher`) consuming <2.5 MB RAM and 0.0% CPU at idle.
- **Multi-variant Distribution**:
  - `MatrixModule-v1.0.0.zip` (Default: PlayIntegrityFork v19 + TEESimulator-RS)
  - `MatrixModule-v1.0.0-inject.zip` (PlayIntegrityFix inject-s fallback)
  - `MatrixModule-v1.0.0-nopif.zip` (Lite variant for custom PIF setups)

### Support & Donation
- **Buy Me a Coffee**: [buymeacoffee.com/pratikmengal](https://buymeacoffee.com/pratikmengal)
- **UPI ID**: `pratikmengal@ptaxis`
- **Author**: Pratik Mengal ([@mengalpratik](https://github.com/mengalpratik))
