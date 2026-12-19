#!/usr/bin/env bash
# Build OpenWrt for the Adtran SDG 854-v6 / 854-6 (MT7622A).
# Device support: Tomasz Maciej Nowak's "[PATCH v2] mediatek: add support for
# Adtran SDG 854-6/v6" series on openwrt-devel (July 2026). Skips patching if
# the device has since been merged upstream.
#
# Debian/Ubuntu, normal user. ~15 GB disk.
# Usage: ./build-854v6.sh [workdir]

set -euo pipefail

WORKDIR="${1:-$HOME/openwrt-854v6}"
ARCHIVE_URL="https://lists.openwrt.org/pipermail/openwrt-devel/2026-July.txt.gz"
DEVICE="adtran_sdg-854-6"
JOBS="$(nproc)"

# Built into the image. res1 (rootfs + overlay) is ~78 MB, so nothing huge.
# Unknown names are reported and skipped.
# Added services: e2fsprogs (extroot), adguardhome (replaces adblock-fast and
# https-dns-proxy), mosquitto (MQTT for Home Assistant), rsyslog (log
# collector), rtl_433 (433 MHz sensors), ser2net + USB serial drivers
# (network Zigbee stick), p910nd + usb-printer (print server).
EXTRA_PACKAGES="
  wpad-mbedtls usteer luci-app-usteer
  kmod-usb-storage kmod-usb-storage-uas block-mount usbutils
  kmod-fs-ext4 kmod-fs-vfat kmod-fs-exfat kmod-fs-ntfs3 kmod-fs-f2fs
  kmod-nls-cp437 kmod-nls-iso8859-1 kmod-nls-utf8
  ksmbd-server luci-app-ksmbd
  kmod-wireguard wireguard-tools luci-proto-wireguard
  sqm-scripts luci-app-sqm kmod-sched-cake
  ddns-scripts luci-app-ddns
  miniupnpd-nftables luci-app-upnp
  nlbwmon luci-app-nlbwmon
  watchcat luci-app-watchcat
  etherwake luci-app-wol
  mwan3 luci-app-mwan3
  kmod-usb-net-qmi-wwan uqmi luci-proto-qmi
  kmod-usb-net-cdc-mbim umbim luci-proto-mbim
  kmod-usb-net-rndis kmod-usb-net-cdc-ether kmod-usb-net-ipheth kmod-usb-serial-option
  ttyd luci-app-ttyd
  luci-app-sfp-info ethtool-full ip-full
  htop nano tcpdump iperf3 curl
  vnstat2 luci-app-vnstat2
  luci-app-statistics collectd-mod-cpu collectd-mod-load collectd-mod-memory
  collectd-mod-interface collectd-mod-iwinfo collectd-mod-ping collectd-mod-thermal
  collectd-mod-uptime collectd-mod-rrdtool
  relayd luci-proto-relay
  avahi-nodbus-daemon
  luci-mod-rpc
  snmpd luci-app-snmpd
  banip luci-app-banip
  e2fsprogs
  adguardhome luci-app-adguardhome
  mosquitto-ssl mosquitto-client-ssl luci-app-mosquitto
  rsyslog
  rtl_433 rtl-sdr
  ser2net luci-app-ser2net
  kmod-usb-serial-cp210x kmod-usb-serial-ch341 kmod-usb-serial-ftdi
  kmod-usb-serial-pl2303 kmod-usb-acm
  p910nd luci-app-p910nd kmod-usb-printer
"

# Built as separate .apk files only, e.g. "adguardhome tailscale dockerd".
MODULE_PACKAGES=""

mkdir -p "$WORKDIR"

# Terminal gets progress lines only; everything else goes to the log.
LOGDIR="${LOGDIR:-$WORKDIR/logs}"
mkdir -p "$LOGDIR"
LOG="$LOGDIR/build-$(date +%Y%m%d-%H%M%S).log"
exec 3>&1              # fd 3 = the terminal
exec >>"$LOG" 2>&1     # everything else = the log file

PCT=0
STEP="starting"
step() {
  PCT=$1; shift; STEP="$*"
  printf '[%3d%%] %s\n' "$PCT" "$STEP" >&3
  printf '\n===== [%3d%%] %s (%s) =====\n' "$PCT" "$STEP" "$(date +%H:%M:%S)"
}
info() {
  printf '       %s\n' "$*" >&3
  printf '%s\n' "$*"
}
on_exit() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    {
      echo
      echo "FAILED during: $STEP (exit code $rc)"
      echo "---------- last 80 lines of the log ----------"
      tail -80 "$LOG"
      echo "----------------------------------------------"
      echo "Full log: $LOG"
      echo "Include the lines above if you open an issue."
    } >&3
  fi
}
trap on_exit EXIT

# Turns the very long make output into a few progress lines (estimates)
build_progress() {
  awk '
    BEGIN { p = 25; n = 0 }
    function show(pc, msg) { if (pc > p) { p = pc; printf("[%3d%%] %s\n", pc, msg); fflush() } }
    / make\[[0-9]+\] tools\/compile/      { show(28, "Building host tools") }
    / make\[[0-9]+\] toolchain\/compile/  { show(40, "Building the cross-compiler (slowest part)") }
    / make\[[0-9]+\] target\/compile/     { show(55, "Building the Linux kernel") }
    / make\[[0-9]+\] package\/compile/    { show(62, "Building packages") }
    / -C [^ ]+ (host-)?compile$/ && p >= 62 && p < 88 {
      n++
      if (n % 40 == 0) {
        q = 62 + int(n / 15); if (q > 87) q = 87
        if (q > p) p = q
        printf("[%3d%%] Building packages (%d done)\n", p, n); fflush()
      }
    }
    / make\[[0-9]+\] package\/install/    { show(88, "Installing packages into the image") }
    / make\[[0-9]+\] target\/install/     { show(93, "Creating firmware images") }
    / make\[[0-9]+\] package\/index/      { show(96, "Indexing installable packages") }
    /ERROR: .* failed to build/           { l = $0; sub(/^ +/, "", l); printf("       %s (optional packages: build continues)\n", l); fflush() }
  ' >&3
}

START=$SECONDS
step 0 "Starting build for the Adtran 854-v6"
info "Log file: $LOG"

if [ "${SKIP_APT:-0}" != "1" ]; then
  step 2 "Installing build prerequisites (sudo)"
  sudo apt-get update
  sudo apt-get install -y build-essential clang flex bison g++ gawk gcc-multilib \
    g++-multilib gettext git libncurses-dev libssl-dev python3-setuptools \
    rsync swig unzip zlib1g-dev file wget curl python3 python3-dev
fi

cd "$WORKDIR"

step 4 "Getting the OpenWrt source (first run downloads about 320 MB)"
if [ ! -d openwrt ]; then
  git clone https://github.com/openwrt/openwrt.git
fi
cd openwrt
# git am needs a committer identity; keep it local to this repo
git config user.name "OpenWrt Builder"
git config user.email "builder@localhost"
# Clear any half-finished patch attempt from an earlier run
git am --abort >/dev/null 2>&1 || true
git fetch origin
git checkout -f -B build-854v6 origin/main

if grep -q "Device/${DEVICE}" target/linux/mediatek/image/mt7622.mk; then
  step 14 "Device ${DEVICE} already supported in main, no patches needed"
else
  mkdir -p ../patches
  rm -f ../patches/*.patch ../patches/*.mbox

  step 8 "Fetching the 854-v6 patch series"
  wget -q -O ../patches/2026-July.txt.gz "$ARCHIVE_URL"
  python3 -I - ../patches/2026-July.txt.gz ../patches <<'PY'
import gzip, mailbox, os, re, sys, tempfile
from email.header import decode_header, make_header
src, outdir = sys.argv[1], sys.argv[2]
tmp = tempfile.NamedTemporaryFile(delete=False, suffix=".mbox")
tmp.write(gzip.open(src, "rb").read()); tmp.close()
want = re.compile(r"^\[PATCH v2 ([1-6])/6\]")
found = {}
for msg in mailbox.mbox(tmp.name):
    subj = re.sub(r"\s+", " ", str(make_header(decode_header(msg.get("Subject", ""))))).strip()
    m = want.match(subj)
    if not m or "Nowak" not in (msg.get("From") or ""):
        continue
    # decode=True only undoes an encoding the message itself declares;
    # the body text is otherwise kept byte for byte
    body = msg.get_payload(decode=True)
    if body is None:
        continue
    body = body.decode("utf-8", "replace")
    body = re.sub(r"^((?:From|Signed-off-by|Tested-by): .*?<)(\S+) at (\S+>)",
                  r"\1\2@\3", body, flags=re.M)
    # Mailman rewrites "x@y" as "x at y"; in device-tree files that breaks
    # node names like memory@40000000, so undo it on added lines there
    out, cur = [], ""
    for line in body.split("\n"):
        mm = re.match(r"^diff --git a/(\S+) ", line)
        if mm:
            cur = mm.group(1)
        elif cur.endswith((".dts", ".dtsi")) and line.startswith("+") and not line.startswith("+++"):
            line = re.sub(r"([\w.+,-]) at ([\w.+-])", r"\1@\2", line)
        out.append(line)
    body = "\n".join(out)
    found[int(m.group(1))] = ("From: Tomasz Maciej Nowak <tmn505@terefe.re>\n"
                              f"Date: {msg.get('Date')}\nSubject: {subj}\n\n" + body)
os.unlink(tmp.name)
missing = [n for n in range(1, 7) if n not in found]
if missing:
    sys.exit(f"Could not find v2 patches {missing} in the archive")
for n in range(1, 7):
    open(os.path.join(outdir, f"{n:04d}.patch"), "w").write(found[n])
print("Extracted 6 patches")
PY
  PATCHES=(../patches/000*.patch)

  # Find the newest main commit whose files match what the patches expect
  find_base() {
    python3 -I - "$@" <<'PY'
import re, subprocess, sys
want, seen = {}, set()
for path in sys.argv[1:]:
    cur = None
    for line in open(path, errors="replace"):
        m = re.match(r"^diff --git a/(\S+) b/\S+", line)
        if m:
            cur = m.group(1); continue
        m = re.match(r"^index ([0-9a-f]+)\.\.", line)
        if m and cur and cur not in seen:
            seen.add(cur)
            if set(m.group(1)) != {"0"}:
                want[cur] = m.group(1)
            cur = None
if not want:
    sys.exit(1)
files = sorted(want)
revs = subprocess.run(["git", "rev-list", "--since=2026-04-01", "--until=2026-08-31",
                       "origin/main"], capture_output=True, text=True).stdout.split()
for rev in revs:
    out = subprocess.run(["git", "ls-tree", rev, "--"] + files,
                         capture_output=True, text=True).stdout
    have = {l.split("\t")[1]: l.split()[2] for l in out.splitlines()}
    if all(f in have and have[f].startswith(want[f]) for f in files):
        print(rev); sys.exit(0)
sys.exit(1)
PY
  }

  step 10 "Finding the OpenWrt version the patches were written for"
  if BASE="$(find_base "${PATCHES[@]}")"; then
    info "Base: $BASE ($(git log -1 --format=%cd --date=short "$BASE"))"
  else
    BASE="$(git rev-list -n1 --before=2026-07-17 origin/main)"
    info "No exact match; using main as of 2026-07-17: $BASE"
  fi
  git checkout -f -B build-854v6 "$BASE"

  # Patches 1-2: the archive copy of patch 2 has whitespace damage, so take
  # both from the author's own GitHub fork (verified to apply on this base)
  step 12 "Applying patches 1-2 (from the author's GitHub fork)"
  git fetch -q https://github.com/tmn505/openwrt.git multi-dtb
  P1="$(git log --format=%H -n 20 FETCH_HEAD --grep='^sunxi: image: use global DTS variables$' | head -1)"
  P2="$(git log --format=%H -n 20 FETCH_HEAD --grep='^treewide: fit: hardcode dtb location in arguments$' | head -1)"
  [ -n "$P1" ] && [ -n "$P2" ] || { echo "Could not find patches 1-2 in the fork"; exit 1; }
  git cherry-pick "$P1" "$P2"

  # Report whether the fork's patch 2 gives the same files as the v2 patch 2
  CMP="$(python3 -I - ../patches/0002.patch <<'PY' || true
import re, subprocess, sys
cur, same, diff = None, 0, []
for line in open(sys.argv[1], errors="replace"):
    m = re.match(r"^diff --git a/(\S+) b/\S+", line)
    if m: cur = m.group(1); continue
    m = re.match(r"^index [0-9a-f]+\.\.([0-9a-f]+)", line)
    if m and cur:
        out = subprocess.run(["git", "rev-parse", f"HEAD:{cur}"], capture_output=True, text=True).stdout.strip()
        (same := same + 1) if out.startswith(m.group(1)) else diff.append(cur)
        cur = None
print(f"Fork patch 2 vs v2 patch 2: {same} files identical, {len(diff)} different {diff[:5]}")
PY
)"
  info "$CMP"

  apply_am() {
    set +e
    git am -3 "$@" 2>&1 | tee -a ../patches/am.log
    local rc=${PIPESTATUS[0]}
    set -e
    return "$rc"
  }

  step 14 "Applying patches 3-6"
  : > ../patches/am.log
  if ! apply_am ../patches/0003.patch ../patches/0004.patch ../patches/0005.patch ../patches/0006.patch; then
    # Retry the remaining patches tolerating mangled whitespace
    info "Retrying the remaining patches with whitespace damage ignored"
    REMAIN=()
    if [ -d .git/rebase-apply ]; then
      NEXT="$(cat .git/rebase-apply/next)"; LAST="$(cat .git/rebase-apply/last)"
      git am --quit || true          # keep patches already applied
      git reset -q --hard HEAD       # drop the half-applied one
      for i in $(seq "$NEXT" "$LAST"); do REMAIN+=("../patches/000$((i + 2)).patch"); done
    fi
    if [ "${#REMAIN[@]}" -eq 0 ] || ! apply_am --ignore-whitespace "${REMAIN[@]}"; then
      echo
      echo "===== Diagnostics ====="
      git am --show-current-patch=diff > ../patches/current.diff 2>/dev/null || true
      LINE="$(grep -o 'corrupt patch at line [0-9]*' ../patches/am.log | grep -o '[0-9]*$' | tail -1 || true)"
      if [ -n "$LINE" ]; then
        echo "--- current patch, lines $((LINE-10)) to $((LINE+3)) (cat -A shows hidden characters) ---"
        sed -n "$((LINE-10)),$((LINE+3))p" ../patches/current.diff | cat -A
      fi
      FAIL="$(grep -o 'patch failed: [^ ]*' ../patches/am.log | tail -3 || true)"
      if [ -n "$FAIL" ]; then
        echo "--- failing hunks ---"; echo "$FAIL"
        F="$(echo "$FAIL" | tail -1 | sed 's/patch failed: //; s/:[0-9]*$//')"
        echo "--- that file's part of the patch (first 60 lines, cat -A) ---"
        awk -v f="$F" '/^diff --git/{p=($3=="a/"f)} p' ../patches/current.diff | head -60 | cat -A
      fi
      git am --abort || true
      echo "Patches failed. Include everything from 'Applying patches 1-2' down if you open an issue."
      exit 1
    fi
  fi
fi

# Feeds (package lists) must match the age of the core tree, or many
# packages break. Pin every feed to its last commit before the base date.
FEED_DATE=""
if [ -n "${BASE:-}" ]; then
  FEED_DATE="$(git log -1 --format=%cI "$BASE")"
fi
MARKER="feeds/.pinned-${FEED_DATE//[^0-9]/}"

if [ -n "$FEED_DATE" ] && [ -f "$MARKER" ]; then
  step 16 "Package lists already pinned to $FEED_DATE"
  ./scripts/feeds update -i
else
  step 16 "Downloading package lists (feeds)"
  ./scripts/feeds update -a
  if [ -n "$FEED_DATE" ]; then
    info "Pinning package lists to their state on ${FEED_DATE%%T*}"
    for d in feeds/*/; do
      d="${d%/}"
      [ -d "$d/.git" ] || continue
      git -C "$d" fetch -q --shallow-since=2026-04-01 2>/dev/null \
        || git -C "$d" fetch -q --unshallow 2>/dev/null || true
      C="$(git -C "$d" rev-list -n1 --before="$FEED_DATE" HEAD)"
      if [ -n "$C" ]; then
        git -C "$d" checkout -q "$C"
        echo "  $(basename "$d"): $(git -C "$d" log -1 --format='%h %cd' --date=short)"
      else
        echo "  $(basename "$d"): no commit before $FEED_DATE found, leaving as is"
      fi
    done
    rm -f feeds/.pinned-*
    touch "$MARKER"
    ./scripts/feeds update -i
  fi
fi

# Only the web interface is needed from the feeds; everything else in the
# image comes from the core tree
step 19 "Selecting packages"
./scripts/feeds uninstall -a >/dev/null 2>&1 || true
./scripts/feeds install luci luci-ssl
# shellcheck disable=SC2086
./scripts/feeds install $EXTRA_PACKAGES $MODULE_PACKAGES 2>&1 | grep -v "^WARNING: No feed for package" || true

step 20 "Writing the build configuration"
# First-boot defaults for the added services. The marker keeps this from
# overwriting your own changes after later sysupgrades.
mkdir -p files/etc/uci-defaults
cat > files/etc/uci-defaults/95-854v6-services <<'EOF2'
#!/bin/sh
[ "$(uci -q get system.@system[0].svc_defaults)" = 1 ] && exit 0
# rsyslog: only collect logs from other devices; leave logread alone.
uci -q delete rsyslog.syslog.modules
while uci -q delete rsyslog.@selector[0]; do :; done
uci set rsyslog.syslog.udp_input='1'
uci set rsyslog.syslog.udp_input_port='514'
uci add rsyslog selector >/dev/null
uci set rsyslog.@selector[-1].source='*.*'
uci set rsyslog.@selector[-1].destination='/srv/logs/remote.log'
uci commit rsyslog
mkdir -p /srv/logs
# AdGuard Home: keep stats and query logs on flash instead of RAM.
uci set adguardhome.config.work_dir='/srv/adguardhome'
uci commit adguardhome
uci set system.@system[0].svc_defaults='1'
uci commit system
exit 0
EOF2
cat > .config <<EOF
CONFIG_TARGET_mediatek=y
CONFIG_TARGET_mediatek_mt7622=y
CONFIG_TARGET_MULTI_PROFILE=n
CONFIG_TARGET_mediatek_mt7622_DEVICE_${DEVICE}=y
CONFIG_TARGET_ROOTFS_INITRAMFS=y
CONFIG_PACKAGE_luci=y
CONFIG_PACKAGE_luci-ssl=y
# Full hostapd (WPA3-Enterprise, 802.11r roaming, mesh) instead of the basic one
CONFIG_PACKAGE_wpad-basic-mbedtls=n
# Build every kernel driver as an installable package matching this kernel
CONFIG_ALL_KMODS=y
EOF
for p in $EXTRA_PACKAGES; do echo "CONFIG_PACKAGE_${p}=y" >> .config; done
for p in $MODULE_PACKAGES; do echo "CONFIG_PACKAGE_${p}=m" >> .config; done
make defconfig

MISSING=""
for p in $EXTRA_PACKAGES; do
  grep -q "^CONFIG_PACKAGE_${p}=y" .config || MISSING="$MISSING $p"
done
[ -n "$MISSING" ] && info "NOTE: not available in this OpenWrt version, skipped:$MISSING"
MISSING=""
for p in $MODULE_PACKAGES; do
  grep -qE "^CONFIG_PACKAGE_${p}=(m|y)" .config || MISSING="$MISSING $p"
done
[ -n "$MISSING" ] && info "NOTE: optional big apps not available, skipped:$MISSING"

grep -q "CONFIG_TARGET_mediatek_mt7622_DEVICE_${DEVICE}=y" .config \
  || { echo "Device profile missing from .config; patches did not take"; exit 1; }

step 22 "Downloading source code for all components"
if ! make download -j"$JOBS"; then
  info "Some downloads failed; retrying one at a time"
  if ! make download -j1; then
    info "Downloads still failing; collecting details"
    make download -j1 V=s > ../download.log 2>&1 || true
    echo "===== Download diagnostics ====="
    echo "--- disk space ---"; df -h . | tail -1
    echo "--- network check ---"
    for u in https://ftp.gnu.org https://cdn.kernel.org https://sources.openwrt.org; do
      printf '%s: ' "$u"; curl -sS -o /dev/null -m 15 -w '%{http_code}\n' "$u" 2>&1 | tail -1
    done
    echo "--- error lines ---"
    grep -iE 'hash|mismatch|curl:|wget:|resolve|refused|timed out|no space|error|failed' ../download.log \
      | grep -v '^WARNING' | head -40
    echo "--- last 25 lines ---"
    tail -25 ../download.log
    echo "Include everything from 'Download diagnostics' down if you open an issue."
    exit 1
  fi
fi

step 25 "Compiling (the long part; percentages below are estimates)"
set +e
make -j"$JOBS" IGNORE_ERRORS=m 2>&1 | tee -a "$LOG" | build_progress
RC=${PIPESTATUS[0]}
set -e
if [ "$RC" -ne 0 ]; then
  step 90 "Build stopped; retrying single-threaded with full detail (slow)"
  set +e
  make -j1 V=s IGNORE_ERRORS=m 2>&1 | tee -a "$LOG" | build_progress
  RC=${PIPESTATUS[0]}
  set -e
  [ "$RC" -eq 0 ] || exit "$RC"
fi

# Size check: kernel must fit "boot" (19 MB), system must fit "res1" (78 MB)
step 98 "Checking image sizes"
ROOTFS="$(find build_dir -maxdepth 3 -path "*linux-mediatek_mt7622/root.squashfs" -print -quit 2>/dev/null)"
if [ -n "$ROOTFS" ]; then
  SZ=$(( $(stat -c %s "$ROOTFS") / 1048576 ))
  info "System (squashfs) size: ${SZ} MB of about 78 MB available"
  [ "$SZ" -gt 55 ] && info "WARNING: little room left for settings; consider trimming EXTRA_PACKAGES"
fi
KMODS=$(find bin/targets/mediatek/mt7622/packages -maxdepth 1 -type f 2>/dev/null | wc -l)
info "Installable driver packages built: $KMODS"

ELAPSED=$(( SECONDS - START ))
step 100 "Done in $(( ELAPSED / 3600 ))h $(( ELAPSED % 3600 / 60 ))m"
for f in bin/targets/mediatek/mt7622/*854*; do
  [ -e "$f" ] && info "$(du -h "$f" | cut -f1)  $(basename "$f")"
done
info "Full log: $LOG"
