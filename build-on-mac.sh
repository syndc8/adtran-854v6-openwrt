#!/usr/bin/env bash
# Runs build-854v6.sh in an Ubuntu container on macOS.
# The source tree lives in a named Docker volume because the OpenWrt build
# needs a case-sensitive filesystem and APFS usually isn't. Output -> ./out
#
# Give Docker at least 4 CPUs, 8 GB RAM, 30 GB disk.
# Usage: ./build-on-mac.sh  (build-854v6.sh must be in the same folder)

set -euo pipefail
cd "$(dirname "$0")"

IMAGE="openwrt-854v6-builder"
VOLUME="openwrt-854v6-src"

[ -f build-854v6.sh ] || { echo "build-854v6.sh must be in this folder"; exit 1; }
docker info >/dev/null 2>&1 || { echo "Docker is not running. Start Docker Desktop first."; exit 1; }

mkdir -p docker-ctx out
cp build-854v6.sh docker-ctx/

cat > docker-ctx/Dockerfile <<'EOF'
FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential clang flex bison g++ gawk gcc-multilib g++-multilib \
      gettext git libncurses-dev libssl-dev python3-setuptools rsync swig \
      unzip zlib1g-dev file wget curl python3 python3-dev ca-certificates \
      time xz-utils bzip2 patch perl \
    && rm -rf /var/lib/apt/lists/*
# OpenWrt refuses to build as root, so use a normal user
RUN useradd -m -s /bin/bash builder \
    && mkdir -p /home/builder/work \
    && chown builder:builder /home/builder/work
COPY --chown=builder:builder build-854v6.sh /home/builder/build-854v6.sh
RUN chmod +x /home/builder/build-854v6.sh
USER builder
WORKDIR /home/builder
ENV SKIP_APT=1
EOF

mkdir -p out/logs
STAMP="$(date +%Y%m%d-%H%M%S)"
echo "[  0%] Preparing the build container"
if ! docker build --platform linux/amd64 -t "$IMAGE" docker-ctx > "out/logs/docker-image-$STAMP.log" 2>&1; then
  echo "FAILED: building the container image. Last lines:"
  tail -30 "out/logs/docker-image-$STAMP.log"
  echo "Full log: $PWD/out/logs/docker-image-$STAMP.log"
  exit 1
fi

docker volume inspect "$VOLUME" >/dev/null 2>&1 || docker volume create "$VOLUME" >/dev/null

docker run --rm -it --platform linux/amd64 \
  -e LOGDIR=/out/logs \
  -v "$VOLUME":/home/builder/work \
  -v "$PWD/out":/out \
  "$IMAGE" bash -c '
    set -e
    ./build-854v6.sh /home/builder/work
    cp /home/builder/work/openwrt/bin/targets/mediatek/mt7622/*854* /out/ 2>/dev/null \
      || cp /home/builder/work/openwrt/bin/targets/mediatek/mt7622/* /out/
    # Installable packages that match this kernel (drivers and apps)
    rm -rf /out/packages; mkdir -p /out/packages
    cp -r /home/builder/work/openwrt/bin/targets/mediatek/mt7622/packages /out/packages/kmods 2>/dev/null || true
    cp -r /home/builder/work/openwrt/bin/packages/. /out/packages/ 2>/dev/null || true
  '

echo
echo "Firmware files:   $PWD/out"
for f in out/*854*; do [ -e "$f" ] && echo "  $(du -h "$f" | cut -f1)  $(basename "$f")"; done
echo "Driver packages:  $PWD/out/packages"
echo "Build logs:       $PWD/out/logs"
echo
echo "To remove the build environment later:"
echo "  docker volume rm openwrt-854v6-src && docker image rm openwrt-854v6-builder"
