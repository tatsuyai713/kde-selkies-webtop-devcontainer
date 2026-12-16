# syntax=docker/dockerfile:1

###########################################
# Stage 1: Alpine rootfs builder
###########################################
# Release codename (jammy, noble, resolute); also selects the Docker Hub image
# that the Ubuntu rootfs stage falls back to.
ARG UBUNTU_REL=noble

# Build NVDEC's VA-API interface separately. Keep the compiler out of the runtime.
FROM ubuntu:24.04 AS nvdec-driver
ADD --checksum=sha256:f977c789945a2fde4d6b01e3bc526bcf9d4d5e49715a2de1f7ee5994b634229e https://codeload.github.com/elFarto/nvidia-vaapi-driver/tar.gz/c599fb8790d0bdaadf4f695bd52be6ce61962af9 /tmp/nvdriver.tar.gz
RUN set -eu; mkdir -p /out; \
    if [ "$(dpkg --print-architecture)" = amd64 ]; then \
      apt-get update; \
      apt-get install -y --no-install-recommends gcc libc6-dev meson ninja-build pkg-config libegl-dev libdrm-dev libva-dev libffmpeg-nvenc-dev; \
      mkdir /src; tar -xzf /tmp/nvdriver.tar.gz -C /src --strip-components=1; \
      meson setup /build /src --buildtype=release; ninja -C /build; \
      install -Dm755 /build/nvidia_drv_video.so /out/usr/lib/x86_64-linux-gnu/dri/nvidia_drv_video.so; \
      install -Dm644 /src/COPYING /out/usr/share/doc/nvidia-vaapi-driver/copyright; \
    fi

FROM alpine:3.21 AS alpine-rootfs-stage

ARG S6_OVERLAY_VERSION="3.2.1.0"
ARG ROOTFS=/root-out
ARG REL=v3.21
ARG ALPINE_ARCH=x86_64
ARG S6_OVERLAY_ARCH=x86_64
ARG MIRROR=http://dl-cdn.alpinelinux.org/alpine
ARG PACKAGES=alpine-baselayout,alpine-keys,apk-tools,busybox,libc-utils

# install packages
RUN \
  apk add --no-cache bash xz


# build rootfs
RUN \
  mkdir -p "${ROOTFS}/etc/apk" && \
  { \
    echo "${MIRROR}/${REL}/main"; \
    echo "${MIRROR}/${REL}/community"; \
  } > "${ROOTFS}/etc/apk/repositories" && \
  apk --root "${ROOTFS}" --no-cache --keys-dir /etc/apk/keys add --arch ${ALPINE_ARCH} --initdb ${PACKAGES//,/ } && \
  sed -i -e 's/^root::/root:!:/' /root-out/etc/shadow

# add s6 overlay
ADD https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-noarch.tar.xz /tmp
RUN tar -C /root-out -Jxpf /tmp/s6-overlay-noarch.tar.xz
ADD https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-${S6_OVERLAY_ARCH}.tar.xz /tmp
RUN tar -C /root-out -Jxpf /tmp/s6-overlay-${S6_OVERLAY_ARCH}.tar.xz

# add s6 optional symlinks
ADD https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-symlinks-noarch.tar.xz /tmp
RUN tar -C /root-out -Jxpf /tmp/s6-overlay-symlinks-noarch.tar.xz && unlink /root-out/usr/bin/with-contenv
ADD https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-symlinks-arch.tar.xz /tmp
RUN tar -C /root-out -Jxpf /tmp/s6-overlay-symlinks-arch.tar.xz


###########################################
# Stage 1b: legacy WSL2 VA-API browser compatibility driver
###########################################
# Retained for the existing browser launchers. Selkies uses the separately
# pinned 25.2.8 video stack below, not this legacy encoder implementation.
FROM ubuntu:22.04 AS wsl-vaapi-legacy-stage

ARG TARGETARCH
RUN set -eux; \
  mkdir -p /legacy-out; \
  if [ "${TARGETARCH}" = "amd64" ]; then \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      mesa-va-drivers libllvm15; \
    cp -L /usr/lib/x86_64-linux-gnu/dri/d3d12_drv_video.so /legacy-out/; \
    cp -L /usr/lib/x86_64-linux-gnu/libLLVM-15.so.1 /legacy-out/; \
    cp -L /usr/lib/x86_64-linux-gnu/libxml2.so.2 /legacy-out/; \
    cp -L /usr/lib/x86_64-linux-gnu/libicuuc.so.70 /legacy-out/; \
    cp -L /usr/lib/x86_64-linux-gnu/libicudata.so.70 /legacy-out/; \
  fi

###########################################
# Stage 1c: Intel WSL encoder and synchronization compatibility gate
###########################################
FROM ubuntu:24.04 AS wsl-vaapi-stage
ARG TARGETARCH
# Must be the Mesa version noble-updates currently ships (the final image's
# distro Mesa and the libgallium-<version>.so name below have to agree). Pin
# every Mesa binary of the set, otherwise a newer libglx-mesa0 pulled in by
# libva-dev conflicts with the pinned mesa-libgallium.
ARG WSL_VAAPI_MESA_VERSION=25.2.8-0ubuntu0.24.04.5
COPY ubuntu-root/usr/local/src/wsl-vaapi-serialize.c /tmp/wsl-vaapi-serialize.c
COPY pixelflux/test-vaapi-serialize.c /tmp/test-vaapi-serialize.c
RUN set -eux; \
  mkdir -p /vaapi-out /compat-out; \
  if [ "${TARGETARCH}" = "amd64" ]; then \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      "mesa-va-drivers=${WSL_VAAPI_MESA_VERSION}" \
      "mesa-libgallium=${WSL_VAAPI_MESA_VERSION}" \
      "libgl1-mesa-dri=${WSL_VAAPI_MESA_VERSION}" \
      "libglx-mesa0=${WSL_VAAPI_MESA_VERSION}" libllvm20 libva-dev gcc libc6-dev; \
    cp -L /usr/lib/x86_64-linux-gnu/dri/d3d12_drv_video.so /vaapi-out/; \
    cp -L /usr/lib/x86_64-linux-gnu/libLLVM.so.20.1 /vaapi-out/; \
    cp -L /usr/lib/x86_64-linux-gnu/libxml2.so.2 /vaapi-out/; \
    cp -L /usr/lib/x86_64-linux-gnu/libicuuc.so.74 /vaapi-out/; \
    cp -L /usr/lib/x86_64-linux-gnu/libicudata.so.74 /vaapi-out/; \
    cc -shared -fPIC -O2 -Wall -Wextra -Werror /tmp/wsl-vaapi-serialize.c \
      -o /compat-out/wsl-vaapi-serialize.so -ldl -lpthread; \
    cc -DFAKE_VA -shared -fPIC -O2 /tmp/test-vaapi-serialize.c \
      -o /tmp/libfake-va.so -lpthread; \
    cc -O2 /tmp/test-vaapi-serialize.c -L/tmp -lfake-va -Wl,-rpath,/tmp \
      -o /tmp/test-vaapi-serialize -lpthread; \
    status=0; /tmp/test-vaapi-serialize || status=$?; test "${status}" = 1; \
    LD_PRELOAD=/compat-out/wsl-vaapi-serialize.so /tmp/test-vaapi-serialize; \
  fi


###########################################
# Stage 2: Ubuntu rootfs builder
###########################################
# Fallback source of the Ubuntu base rootfs, see "grab base tarball" below.
FROM ubuntu:${UBUNTU_REL} AS ubuntu-official-rootfs

FROM alpine:3 AS ubuntu-rootfs-stage

ARG UBUNTU_ARCH=amd64
ARG UBUNTU_REL
ARG UBUNTU_TAG
ENV REL=${UBUNTU_REL}
ENV ARCH=${UBUNTU_ARCH}
ENV TAG=${UBUNTU_TAG}

# install packages
RUN \
  apk add --no-cache bash curl git jq tzdata xz

# grab base tarball
# The rootfs comes from Canonical's OCI repository on git.launchpad.net. That
# server answers 504 ("Path translation timed out") for minutes at a time, so
# after a few attempts fall back to the rootfs of the official ubuntu image on
# Docker Hub, which is published from the same repository.
RUN --mount=type=bind,from=ubuntu-official-rootfs,source=/,target=/official-rootfs \
  mkdir /root-out && \
  n=0; cloned=false; \
  while [ "${n}" -lt 3 ]; do \
    n=$((n + 1)); \
    if git clone --depth=1 https://git.launchpad.net/cloud-images/+oci/ubuntu-base -b ${TAG} /build; then cloned=true; break; fi; \
    echo "git clone of ubuntu-base failed (attempt ${n} of 3)" >&2; \
    rm -rf /build; \
    if [ "${n}" -lt 3 ]; then sleep $((n * 15)); fi; \
  done; \
  if [ "${cloned}" = "true" ]; then \
    cd /build/oci && \
    DIGEST=$(jq -r '.manifests[0].digest[7:]' < index.json) && \
    cd /build/oci/blobs/sha256 && \
    if jq -e '.layers // empty' < "${DIGEST}" >/dev/null 2>&1; then \
      TARBALL=$(jq -r '.layers[0].digest[7:]' < ${DIGEST}); \
    else \
      MULTIDIGEST=$(jq -r ".manifests[] | select(.platform.architecture == \"${ARCH}\") | .digest[7:]" < ${DIGEST}) && \
      TARBALL=$(jq -r '.layers[0].digest[7:]' < ${MULTIDIGEST}); \
    fi && \
    tar xf ${TARBALL} -C /root-out; \
  else \
    echo "Using the rootfs of the Docker Hub image ubuntu:${REL} instead" >&2; \
    cp -a /official-rootfs/. /root-out/; \
  fi && \
  test -x /root-out/usr/bin/apt-get && \
  rm -rf \
    /root-out/var/log/* \
    /root-out/home/ubuntu \
    /root-out/root/{.ssh,.bashrc,.profile} \
    /build

# set version for s6 overlay
ARG S6_OVERLAY_VERSION="3.2.1.0"
ARG S6_OVERLAY_ARCH="x86_64"

# add s6 overlay
ADD https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-noarch.tar.xz /tmp
RUN tar -C /root-out -Jxpf /tmp/s6-overlay-noarch.tar.xz
ADD https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-${S6_OVERLAY_ARCH}.tar.xz /tmp
RUN tar -C /root-out -Jxpf /tmp/s6-overlay-${S6_OVERLAY_ARCH}.tar.xz

# add s6 optional symlinks
ADD https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-symlinks-noarch.tar.xz /tmp
RUN tar -C /root-out -Jxpf /tmp/s6-overlay-symlinks-noarch.tar.xz && unlink /root-out/usr/bin/with-contenv
ADD https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-symlinks-arch.tar.xz /tmp
RUN tar -C /root-out -Jxpf /tmp/s6-overlay-symlinks-arch.tar.xz


###########################################
# Stage 3: Ubuntu base temp
###########################################
FROM scratch AS ubuntu-base-temp

COPY --from=ubuntu-rootfs-stage /root-out/ /

# Ubuntu 22.04 arm64 only: /sbin/ldconfig.real (a static-pie binary of glibc
# 2.35) segfaults at random under QEMU user emulation (seen with QEMU 10.2.3,
# which is how the arm64 image is built on an amd64 host). The libc-bin
# trigger runs it after every package installation and retries once; when
# both runs crash, dpkg fails ("libc-bin ... returned error exit status 139")
# and the build stops. Put a wrapper in front of it that runs it again while
# it dies from SIGSEGV. On real arm64 hardware it never crashes, so the
# wrapper then only passes the call through.
RUN set -eu; \
  if [ "$(dpkg --print-architecture)" = "arm64" ] && [ "$(. /etc/os-release && echo "${VERSION_ID}")" = "22.04" ]; then \
    dpkg-divert --add --no-rename --divert /sbin/ldconfig.real.distrib /sbin/ldconfig.real; \
    mv /sbin/ldconfig.real /sbin/ldconfig.real.distrib; \
    printf '%s\n' \
      '#!/bin/sh' \
      '# Retry wrapper, see linuxserver-kde.base.dockerfile (QEMU user emulation).' \
      'n=0' \
      'while :; do' \
      '  /sbin/ldconfig.real.distrib "$@"; rc=$?' \
      '  [ "${rc}" -ne 139 ] && exit "${rc}"' \
      '  n=$((n + 1))' \
      '  [ "${n}" -ge 30 ] && exit "${rc}"' \
      'done' \
      > /sbin/ldconfig.real; \
    chmod 755 /sbin/ldconfig.real; \
    /sbin/ldconfig; \
  fi

ARG VERSION
ARG MODS_VERSION="v3"
ARG PKG_INST_VERSION="v1"
ARG LSIOWN_VERSION="v1"
ARG WITHCONTENV_VERSION="v1"

ADD --chmod=755 "https://raw.githubusercontent.com/linuxserver/docker-mods/mod-scripts/docker-mods.${MODS_VERSION}" "/docker-mods"
ADD --chmod=755 "https://raw.githubusercontent.com/linuxserver/docker-mods/mod-scripts/package-install.${PKG_INST_VERSION}" "/etc/s6-overlay/s6-rc.d/init-mods-package-install/run"
ADD --chmod=755 "https://raw.githubusercontent.com/linuxserver/docker-mods/mod-scripts/lsiown.${LSIOWN_VERSION}" "/usr/bin/lsiown"
ADD --chmod=755 "https://raw.githubusercontent.com/linuxserver/docker-mods/mod-scripts/with-contenv.${WITHCONTENV_VERSION}" "/usr/bin/with-contenv"

ARG DEBIAN_FRONTEND="noninteractive"
ENV HOME="/root" \
    LANGUAGE="en_US.UTF-8" \
    LANG="en_US.UTF-8" \
    TERM="xterm" \
    S6_CMD_WAIT_FOR_SERVICES_MAXTIME="0" \
    S6_VERBOSITY=1 \
    S6_STAGE2_HOOK=/docker-mods

# Generate sources.list dynamically based on UBUNTU_REL and arch
ARG UBUNTU_REL
ARG UBUNTU_ARCH
RUN \
  echo "**** Generating sources.list for ${UBUNTU_REL} (${UBUNTU_ARCH}) ****" && \
  if [ "${UBUNTU_ARCH}" = "amd64" ]; then \
    MIRROR="http://archive.ubuntu.com/ubuntu"; \
  else \
    MIRROR="http://ports.ubuntu.com/ubuntu-ports"; \
  fi && \
  echo "deb ${MIRROR} ${UBUNTU_REL} main restricted" > /etc/apt/sources.list && \
  echo "deb-src ${MIRROR} ${UBUNTU_REL} main restricted" >> /etc/apt/sources.list && \
  echo "deb ${MIRROR} ${UBUNTU_REL}-updates main restricted" >> /etc/apt/sources.list && \
  echo "deb-src ${MIRROR} ${UBUNTU_REL}-updates main restricted" >> /etc/apt/sources.list && \
  echo "deb ${MIRROR} ${UBUNTU_REL} universe multiverse" >> /etc/apt/sources.list && \
  echo "deb-src ${MIRROR} ${UBUNTU_REL} universe multiverse" >> /etc/apt/sources.list && \
  echo "deb ${MIRROR} ${UBUNTU_REL}-updates universe multiverse" >> /etc/apt/sources.list && \
  echo "deb-src ${MIRROR} ${UBUNTU_REL}-updates universe multiverse" >> /etc/apt/sources.list && \
  echo "deb ${MIRROR} ${UBUNTU_REL}-security main restricted" >> /etc/apt/sources.list && \
  echo "deb-src ${MIRROR} ${UBUNTU_REL}-security main restricted" >> /etc/apt/sources.list && \
  echo "deb ${MIRROR} ${UBUNTU_REL}-security universe multiverse" >> /etc/apt/sources.list && \
  echo "deb-src ${MIRROR} ${UBUNTU_REL}-security universe multiverse" >> /etc/apt/sources.list

RUN \
  echo "**** Ripped from Ubuntu Docker Logic ****" && \
  rm -f /etc/apt/sources.list.d/ubuntu.sources && \
  set -xe && \
  echo '#!/bin/sh' > /usr/sbin/policy-rc.d && \
  echo 'exit 101' >> /usr/sbin/policy-rc.d && \
  chmod +x /usr/sbin/policy-rc.d && \
  dpkg-divert --local --rename --add /sbin/initctl && \
  cp -a /usr/sbin/policy-rc.d /sbin/initctl && \
  sed -i 's/^exit.*/exit 0/' /sbin/initctl && \
  echo 'force-unsafe-io' > /etc/dpkg/dpkg.cfg.d/docker-apt-speedup && \
  echo 'DPkg::Post-Invoke { "rm -f /var/cache/apt/archives/*.deb /var/cache/apt/archives/partial/*.deb /var/cache/apt/*.bin || true"; };' > /etc/apt/apt.conf.d/docker-clean && \
  echo 'APT::Update::Post-Invoke { "rm -f /var/cache/apt/archives/*.deb /var/cache/apt/archives/partial/*.deb /var/cache/apt/*.bin || true"; };' >> /etc/apt/apt.conf.d/docker-clean && \
  echo 'Dir::Cache::pkgcache ""; Dir::Cache::srcpkgcache "";' >> /etc/apt/apt.conf.d/docker-clean && \
  echo 'Acquire::Languages "none";' > /etc/apt/apt.conf.d/docker-no-languages && \
  echo 'Acquire::GzipIndexes "true"; Acquire::CompressionTypes::Order:: "gz";' > /etc/apt/apt.conf.d/docker-gzip-indexes && \
  echo 'Apt::AutoRemove::SuggestsImportant "false";' > /etc/apt/apt.conf.d/docker-autoremove-suggests && \
  mkdir -p /run/systemd && \
  echo 'docker' > /run/systemd/container && \
  echo "**** install apt-utils and locales ****" && \
  apt-get update && \
  apt-get upgrade -y && \
  apt-get install -y apt-utils locales && \
  echo "**** install packages ****" && \
  apt-get install -y \
    bc catatonit cron curl gnupg jq netcat-openbsd systemd-standalone-sysusers tzdata && \
  echo "**** generate locale ****" && \
  locale-gen en_US.UTF-8 && \
  echo "**** prepare shared folders ****" && \
  mkdir -p /app /config /defaults /opt/selkies-env && \
  echo "**** create video and render groups with standard GIDs ****" && \
  groupadd -g 44 video 2>/dev/null || groupmod -g 44 video 2>/dev/null || true && \
  groupadd -g 106 render 2>/dev/null || groupmod -g 106 render 2>/dev/null || true && \
  echo "**** cleanup ****" && \
  id ubuntu >/dev/null 2>&1 && userdel ubuntu || echo "ubuntu user does not exist, skipping" && \
  apt-get autoremove && \
  apt-get clean && \
  rm -rf /tmp/* /var/lib/apt/lists/* /var/tmp/* /var/log/*

# add local files for ubuntu base
COPY ubuntu-root/ /

###########################################
# Stage 3b: WSL D3D12 graphics compatibility (Ubuntu 24.04 and 26.04)
###########################################
# Private libgallium for WSL D3D12 sessions under /opt/wsl-d3d12-graphics,
# loaded through LD_LIBRARY_PATH by the desktop session, Xvfb and pixelflux;
# distro Mesa stays untouched for native Linux GPUs.
#
# 24.04 (Mesa 25.2.8): Mesa leaves ignored blend/depth/stencil enum members
# zeroed. Some Intel WSL UMD versions validate those members anyway and reject
# KWin's PSO with E_INVALIDARG, after which Mesa terminates kwin_x11; plus the
# BGRX SRV format fix.
#
# 26.04 (Mesa 26.2.4): on the Wayland desktop every damaged wl_shm surface is
# uploaded by KWin with glTexSubImage2D and every frame is read back by
# pixelflux with glReadPixels. Upstream creates a temporary texture and a
# staging buffer for each of those calls, and on WSL each creation is a
# D3DKMTCreateAllocation2 round trip to the Windows driver; the texture upload
# also read back the temporary texture and waited for the GPU. The desktop
# then fell to about one frame per second whenever something moved.
#   mesa-st-temp-texture-reuse.patch: reuse those temporary textures (D3D12
#     screens only; glTexSubImage, glReadPixels, glGetTexImage) and map the
#     upload texture with DISCARD_RANGE.
#   mesa-d3d12-texture-upload-ring.patch: suballocate write-only texture
#     staging from a per-context upload ring.
#   mesa-d3d12-buffer-cache-retention.patch: keep freed buffers for 60 s
#     instead of 1 s, so per-frame glBufferData and staging buffers stop
#     missing the cache. A single allocation regularly took 0.15-2 s on WSL
#     and froze KWin or pixelflux for that long.
#   mesa-d3d12-texture-cache.patch: keep destroyed textures (with their
#     tracked resource state) and hand them out again. KWin recreates its
#     OffscreenEffect texture when the scaled window size rounds differently
#     during a drag; each creation stalled KWin's main thread for 50 ms-2 s.
#     Shareable gbm buffers are never cached: another process (the
#     compositor) may still show a buffer its client already destroyed, and
#     reusing that memory let a new buffer overwrite it on screen.
#   mesa-d3d12-texture-heap.patch: take the memory for textures and for
#     buffers that are not slab-suballocated from a few large heaps that are
#     created once (256 MiB default heaps, 64 MiB upload/readback heaps, at
#     most 4 of each) and only place resources into them, so a texture of a
#     new size no longer allocates GPU memory (measured: committed resource
#     avg 6.7 ms / max 280 ms, placed resource avg 0.3 ms / max 12 ms).
#     Freed ranges are reused; a heap is added only when the existing ones
#     are full. Shareable gbm buffers cannot be placed and are not cached:
#     they are allocated on every creation. The texture cache keeps the
#     other textures for an hour. The
#     per-batch memory budget query (two host round trips per flush) is
#     answered from a 0.5 s snapshot. Edge drags from a cold start: 11-48
#     allocations before; afterwards only shared buffers allocate.
#     D3D12_TEXTURE_HEAP_MB=0 and D3D12_MEMORY_INFO_CACHE_MS=0
#     turn the two parts off.
#   mesa-d3d12-shared-flush-sync.patch: wait for the GPU at a flush when the
#     frame rendered into a buffer another process can see (a Wayland
#     client's window buffer, KWin's output buffer for pixelflux). dma-bufs
#     carry an implicit fence on Linux; D3D12 shared handles under WSL carry
#     none, so the receiver sampled the buffer while the frame was still
#     executing: the repainted region (the lines htop just updated, a panel
#     item) showed the wallpaper and the windows below but not the window on
#     top until the next repaint. Measured in a nested KWin with htop -d 1:
#     22-49 such frames per 70 s before, none from that hop after.
#     D3D12_SHARED_FLUSH_SYNC=0 turns it off. Must stay last in the list (it
#     is generated on top of the texture cache/heap patches).
# Other releases and architectures produce an empty overlay.
FROM ubuntu-base-temp AS wsl-d3d12-mesa-stage

ARG TARGETARCH
# Keep in step with the Mesa each release ships (24.04: noble-updates, also
# WSL_VAAPI_MESA_VERSION above; 26.04: resolute-updates). libgallium is
# version-locked to the distro libEGL/libgbm/dri loader, so the overlay must
# be built from exactly the installed version; the session scripts ignore an
# overlay whose version is not installed.
ARG WSL_D3D12_MESA_VERSION_2404=25.2.8-0ubuntu0.24.04.5
ARG WSL_D3D12_MESA_VERSION_2604=auto
# Cache the toolchain and matching distro sources separately from local changes.
RUN set -eux; \
  case "${TARGETARCH}:$(. /etc/os-release && printf '%s' "$VERSION_ID")" in \
    amd64:24.04) version="$WSL_D3D12_MESA_VERSION_2404" ;; \
    amd64:26.04) version="$WSL_D3D12_MESA_VERSION_2604" ;; \
    *) exit 0 ;; \
  esac; \
  if [ -n "$version" ]; then \
    apt-get update; \
    if [ "$version" = auto ]; then \
      version="$(LC_ALL=C apt-cache policy mesa-libgallium | awk '/Candidate:/ {print $2; exit}')"; \
      test -n "$version" && test "$version" != '(none)' || exit 1; \
    fi; \
    mkdir -p /tmp/mesa-build && cd /tmp/mesa-build; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends devscripts dpkg-dev; \
    apt-get source "mesa=$version"; \
    DEBIAN_FRONTEND=noninteractive apt-get build-dep -y "mesa=$version"; \
  fi

COPY patches/mesa-d3d12-valid-disabled-pso-state.patch /tmp/mesa-d3d12-valid-disabled-pso-state.patch
COPY patches/mesa-d3d12-bgrx-srv-format.patch /tmp/mesa-d3d12-bgrx-srv-format.patch
COPY patches/mesa-d3d12-texture-upload-ring.patch /tmp/mesa-d3d12-texture-upload-ring.patch
COPY patches/mesa-st-temp-texture-reuse.patch /tmp/mesa-st-temp-texture-reuse.patch
COPY patches/mesa-d3d12-buffer-cache-retention.patch /tmp/mesa-d3d12-buffer-cache-retention.patch
COPY patches/mesa-d3d12-texture-cache.patch /tmp/mesa-d3d12-texture-cache.patch
COPY patches/mesa-d3d12-texture-heap.patch /tmp/mesa-d3d12-texture-heap.patch
COPY patches/mesa-d3d12-shared-flush-sync.patch /tmp/mesa-d3d12-shared-flush-sync.patch

RUN set -eux; \
  mkdir -p /mesa-out; \
  ubuntu_version="$(. /etc/os-release && printf '%s' "${VERSION_ID}")"; \
  mesa_version=""; mesa_patches=""; mesa_drivers=d3d12; mesa_extra_opts=""; \
  case "${ubuntu_version}" in \
    24.04) mesa_version="${WSL_D3D12_MESA_VERSION_2404}"; \
           mesa_patches="mesa-d3d12-valid-disabled-pso-state.patch mesa-d3d12-bgrx-srv-format.patch"; \
           mesa_extra_opts="-Dgallium-vdpau=disabled" ;; \
    26.04) mesa_version="${WSL_D3D12_MESA_VERSION_2604}"; \
           mesa_patches="mesa-st-temp-texture-reuse.patch mesa-d3d12-texture-upload-ring.patch mesa-d3d12-buffer-cache-retention.patch mesa-d3d12-texture-cache.patch mesa-d3d12-texture-heap.patch mesa-d3d12-shared-flush-sync.patch"; \
           mesa_drivers=d3d12,llvmpipe,softpipe ;; \
  esac; \
  if [ "${TARGETARCH}" = "amd64" ] && [ -n "${mesa_version}" ]; then \
    cd /tmp/mesa-build/mesa-*/; \
    mesa_version="$(dpkg-parsechangelog -S Version)"; \
    for p in ${mesa_patches}; do patch -p0 < "/tmp/${p}"; done; \
    DEB_BUILD_OPTIONS=nocheck debian/rules override_dh_auto_configure; \
    mesa_build_dir="$(find . -maxdepth 1 -type d -name 'obj-*' -print -quit)"; \
    test -n "${mesa_build_dir}"; \
    meson configure "${mesa_build_dir}" \
      -Dgallium-drivers="${mesa_drivers}" \
      -Dvulkan-drivers= -Dvulkan-layers= \
      -Dbuild-tests=false -Dgallium-rusticl=false \
      -Dgallium-va=disabled ${mesa_extra_opts}; \
    ninja -C "${mesa_build_dir}" -j"$(nproc)" \
      "src/gallium/targets/dri/libgallium-${mesa_version}.so"; \
    install -Dm644 \
      "${mesa_build_dir}/src/gallium/targets/dri/libgallium-${mesa_version}.so" \
      "/mesa-out/opt/wsl-d3d12-graphics/libgallium-${mesa_version}.so"; \
  fi

###########################################
# Stage 4: Xvfb builder
###########################################
FROM ubuntu-base-temp AS xvfb-builder

COPY /patches /patches
ENV PATCH_VERSION=21 \
    HOME=/config

RUN \
  echo "**** build deps ****" && \
  apt-get update && \
  UBUNTU_VERSION="$(. /etc/os-release && echo ${VERSION_ID})" && \
  if [ "${UBUNTU_VERSION}" = "26.04" ]; then \
    echo "**** Ubuntu ${UBUNTU_VERSION}: use distro Xvfb (DRI3 patch not compatible) ****" && \
    apt-get install -y xvfb; \
  else \
    apt-get install -y devscripts dpkg-dev && \
    apt-get build-dep -y xorg-server; \
  fi

RUN \
  echo "**** get and build xvfb ****" && \
  UBUNTU_VERSION="$(. /etc/os-release && echo ${VERSION_ID})" && \
  mkdir -p /build-out/usr/bin && \
  if [ "${UBUNTU_VERSION}" = "26.04" ]; then \
    cp /usr/bin/Xvfb /build-out/usr/bin/; \
  else \
    apt-get source xorg-server && \
    cd xorg-server-* && \
    cp /patches/${PATCH_VERSION}-xvfb-dri3.patch patch.patch && \
    patch -p0 < patch.patch && \
    awk ' \
      { print } \
      /include \/usr\/share\/dpkg\/architecture.mk/ { \
        print ""; \
        print "GLAMOR_DEP_LIBS := $(shell pkg-config --libs gbm epoxy libdrm)"; \
        print "GLAMOR_DEP_CFLAGS := $(shell pkg-config --cflags gbm epoxy libdrm)"; \
        print "export DEB_LDFLAGS_PREPEND ?= $(GLAMOR_DEP_LIBS)"; \
        print "export DEB_CFLAGS_PREPEND ?= $(GLAMOR_DEP_CFLAGS)"; \
      } \
    ' debian/rules > debian/rules.tmp && mv debian/rules.tmp debian/rules && \
    debuild -us -uc -b && \
    mv debian/xvfb/usr/bin/Xvfb /build-out/usr/bin/; \
  fi


###########################################
# Stage 5: Alpine base temp
###########################################
FROM alpine-rootfs-stage AS alpine-base-temp

COPY --from=alpine-rootfs-stage /root-out/ /

ARG BUILD_DATE
ARG VERSION
ARG MODS_VERSION="v3"
ARG PKG_INST_VERSION="v1"
ARG LSIOWN_VERSION="v1"
ARG WITHCONTENV_VERSION="v1"

ADD --chmod=755 "https://raw.githubusercontent.com/linuxserver/docker-mods/mod-scripts/docker-mods.${MODS_VERSION}" "/docker-mods"
ADD --chmod=755 "https://raw.githubusercontent.com/linuxserver/docker-mods/mod-scripts/package-install.${PKG_INST_VERSION}" "/etc/s6-overlay/s6-rc.d/init-mods-package-install/run"
ADD --chmod=755 "https://raw.githubusercontent.com/linuxserver/docker-mods/mod-scripts/lsiown.${LSIOWN_VERSION}" "/usr/bin/lsiown"
ADD --chmod=755 "https://raw.githubusercontent.com/linuxserver/docker-mods/mod-scripts/with-contenv.${WITHCONTENV_VERSION}" "/usr/bin/with-contenv"

ENV PS1="$(whoami)@$(hostname):$(pwd)\\$ " \
  HOME="/root" \
  TERM="xterm" \
  S6_CMD_WAIT_FOR_SERVICES_MAXTIME="0" \
  S6_VERBOSITY=1 \
  S6_STAGE2_HOOK=/docker-mods

RUN \
  echo "**** install runtime packages ****" && \
  apk add --no-cache \
    alpine-release bash ca-certificates catatonit coreutils curl findutils jq \
    netcat-openbsd procps-ng shadow tzdata && \
  echo "**** prepare shared folders ****" && \
  mkdir -p /app /config /defaults /opt/selkies-env && \
  echo "**** cleanup ****" && \
  rm -rf /tmp/*

# add local files for alpine base
COPY alpine-root/ /


###########################################
# Stage 6: Selkies frontend builder
###########################################
FROM alpine-base-temp AS frontend

# Pinned to selkies main as of 2026-06-02 (when the STREAM_SCALE and wl-paste
# patch scripts were last verified); later upstream commits break the patches.
ARG SELKIES_COMMIT=874b0ca0c31fbebc9f49a02e4729c312b0102e57

RUN \
  echo "**** install build packages ****" && \
  apk add cmake git nodejs npm python3

RUN \
  echo "**** ingest code ****" && \
  git clone https://github.com/selkies-project/selkies.git /src && \
  cd /src && \
  git checkout -f ${SELKIES_COMMIT}

COPY patch-selkies-stream-scale-ui-build.py /tmp/

RUN \
  echo "**** patch source for STREAM_SCALE UI ****" && \
  python3 /tmp/patch-selkies-stream-scale-ui-build.py /src/addons/selkies-web-core

RUN \
  echo "**** build shared core library ****" && \
  cd /src/addons/selkies-web-core && \
  npm install && \
  npm run build && \
  echo "**** build multiple dashboards ****" && \
  DASHBOARDS="selkies-dashboard selkies-dashboard-wish" && \
  mkdir /buildout && \
  for DASH in $DASHBOARDS; do \
    cd /src/addons/$DASH && \
    cp ../selkies-web-core/dist/selkies-core.js src/ && \
    npm install && \
    npm run build && \
    mkdir -p dist/src dist/nginx && \
    cp ../selkies-web-core/dist/selkies-core.js dist/src/ && \
    cp ../universal-touch-gamepad/universalTouchGamepad.js dist/src/ && \
    cp ../selkies-web-core/nginx/* dist/nginx/ && \
    cp -r ../selkies-web-core/dist/jsdb dist/ && \
    mkdir -p /buildout/$DASH && \
    cp -ar dist/* /buildout/$DASH/; \
  done


###########################################
# Stage 7: Selkies base image
###########################################
FROM ubuntu-base-temp AS selkies-base

COPY pixelflux/ /tmp/pixelflux/
COPY patch-selkies-wl-paste-leak-apply.py /tmp/patch-selkies-wl-paste-leak-apply.py

# set version label
ARG VERSION
LABEL build_version="Linuxserver.io version:- ${VERSION}"
LABEL maintainer="thelamer"

# env
ENV DISPLAY=:1 \
    PERL5LIB=/usr/local/bin \
    HOME=/config \
    START_DOCKER=true \
    SELKIES_INTERPOSER=/usr/lib/selkies_joystick_interposer.so \
    NVIDIA_DRIVER_CAPABILITIES=all \
    DISABLE_ZINK=true \
    DISABLE_DRI3=false \
    DPI=96 \
    STREAM_SCALE=1.0 \
    TITLE=Selkies

ARG APT_EXTRA_PACKAGES=""
ARG LIBVA_DEB_URL="https://launchpad.net/ubuntu/+source/libva/2.22.0-3ubuntu2/+build/30591127/+files/libva2_2.22.0-3ubuntu2_amd64.deb"
ARG LIBVA_DEB_URL_ARM64="http://ports.ubuntu.com/ubuntu-ports/pool/main/libv/libva/libva2_2.22.0-3ubuntu2_arm64.deb"
# Optional: jammy-friendly libva deb (built against glibc 2.35). Leave empty to skip on 22.04.
ARG LIBVA_DEB_URL_JAMMY="http://launchpadlibrarian.net/587480468/libva2_2.14.0-1_amd64.deb"
ARG LIBVA_LIBDIR="/usr/lib/x86_64-linux-gnu"
ARG PROOT_ARCH="x86_64"
ARG PROOT_APPS_VERSION="0.3.1"
ARG VIRTUALGL_VERSION="3.1.4"
# Keep in sync with the frontend stage pin above (selkies main as of 2026-06-02).
ARG SELKIES_COMMIT=874b0ca0c31fbebc9f49a02e4729c312b0102e57

# Step 1: Install base system packages and Docker
RUN \
  echo "**** dev deps ****" && \
  apt-get update && \
  DEBIAN_FRONTEND=noninteractive apt-get install --no-install-recommends -y python3-dev && \
  echo "**** enable locales ****" && \
  sed -i '/locale/d' /etc/dpkg/dpkg.cfg.d/excludes && \
  echo "**** install docker ****" && \
  unset VERSION && \
  (curl -fsSL https://get.docker.com | sh || true) && \
  if ! command -v docker >/dev/null 2>&1; then \
    echo "**** get.docker.com unavailable; trying download.docker.com noble packages ****" && \
    { install -m 0755 -d /etc/apt/keyrings && \
      curl --retry 8 --retry-delay 10 --retry-all-errors --connect-timeout 30 --speed-limit 1024 --speed-time 60 -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc && \
      chmod a+r /etc/apt/keyrings/docker.asc && \
      echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu noble stable" > /etc/apt/sources.list.d/docker.list && \
      apt-get update && \
      DEBIAN_FRONTEND=noninteractive apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin; } \
      || { rm -f /etc/apt/sources.list.d/docker.list; apt-get update; false; } || true; \
  fi && \
  if ! command -v docker >/dev/null 2>&1; then \
    echo "**** docker.com is unreachable (blocked network?); installing docker.io from the Ubuntu archive ****" && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y docker.io docker-buildx docker-compose-v2; \
  fi && \
  command -v docker >/dev/null 2>&1 && \
  echo "**** install deps ****" && \
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash - && \
  apt-get update && \
  echo "**** determine Ubuntu version-specific packages ****" && \
  UBUNTU_VERSION=$(lsb_release -rs 2>/dev/null || grep VERSION_ID /etc/os-release | cut -d= -f2 | tr -d '"') && \
  LABWC_PKG="" && \
  MESA_GALLIUM_PKG="" && \
  if [ "$(echo "${UBUNTU_VERSION}" | cut -d. -f1)" -ge 24 ]; then \
    LABWC_PKG="labwc" && \
    MESA_GALLIUM_PKG="mesa-libgallium"; \
  fi && \
  echo "**** Installing packages (Ubuntu ${UBUNTU_VERSION}) ****" && \
  DEBIAN_FRONTEND=noninteractive apt-get install --no-install-recommends -y \
    breeze-cursor-theme ca-certificates cmake console-data dbus-x11 \
    dunst file \
    fonts-noto-cjk fonts-noto-color-emoji fonts-noto-core foot fuse-overlayfs \
    g++ gcc git ${APT_EXTRA_PACKAGES} kbd ${LABWC_PKG} libatk1.0-0 libatk-bridge2.0-0 \
    libev4 libfontenc1 libfreetype6 libgbm1 libgcrypt20 libgirepository-1.0-1 \
    libgl1-mesa-dri libglu1-mesa libgnutls30 libgtk-3.0 libjpeg-turbo8 \
    libyuv0 \
    libnginx-mod-http-fancyindex libnotify-bin libnss3 libnvidia-egl-wayland1 \
    libopus0 libp11-kit0 libpam0g libtasn1-6 libvulkan1 libwayland-client0 \
    libwayland-cursor0 libwayland-egl1 libwayland-server0 libx11-6 \
    libxau6 libxcb1 libxcb-icccm4 libxcb-image0 libxcb-keysyms1 libxcb-render-util0 \
    libxcursor1 libxdmcp6 libxext6 libxfconf-0-3 libxfixes3 libxfont2 libxinerama1 \
    libxkbcommon-dev libxkbcommon-x11-0 libxshmfence1 libxtst6 locales-all make \
    ${MESA_GALLIUM_PKG} mesa-va-drivers mesa-vulkan-drivers mesa-utils vainfo vdpauinfo \
    libvulkan-dev ocl-icd-libopencl1 clinfo libdrm2 libegl1 libgl1 libopengl0 libgles1 libgles2 \
    libglvnd0 libglx0 libglu1 libglvnd-dev \
    nginx openbox openssh-client \
    openssl pciutils procps psmisc pulseaudio pulseaudio-utils python3 python3-venv \
    bash-completion software-properties-common socat ssl-cert stterm sudo tar util-linux vulkan-tools \
    wl-clipboard wtype x11-apps x11-common x11-utils x11-xkb-utils x11-xserver-utils \
    xauth xclip xcvt xdg-utils xdotool xfconf xfonts-base xkb-data xsel \
    xserver-common xserver-xorg-core xserver-xorg-video-amdgpu xserver-xorg-video-ati \
    xserver-xorg-video-nouveau xserver-xorg-video-qxl xserver-xorg-video-dummy \
    xsettingsd xterm xutils xvfb zlib1g zstd && \
  echo "**** install Intel VA drivers (AMD64 only) ****" && \
  ARCH_CUR=$(dpkg --print-architecture) && \
  if [ "${ARCH_CUR}" = "amd64" ]; then \
    apt-get install -y --no-install-recommends i965-va-driver-shaders intel-media-va-driver-; \
    apt-get install -y --no-install-recommends intel-media-va-driver-non-free; \
  fi && \
  apt-get clean && \
  rm -rf /var/lib/apt/lists/*

# Step 2: Install selkies and related components
RUN \
  echo "**** install selkies ****" && \
  curl --retry 8 --retry-delay 10 --retry-all-errors --connect-timeout 30 --speed-limit 1024 --speed-time 60 -o /tmp/selkies.tar.gz -L \
    "https://github.com/selkies-project/selkies/archive/${SELKIES_COMMIT}.tar.gz" && \
  cd /tmp && \
  tar xf selkies.tar.gz && \
  cd selkies-* && \
  sed -i '/cryptography/d' pyproject.toml && \
  # This selkies commit pins python-xlib to the selkies-project/python-xlib fork
  # (archive/master.zip). That repository was deleted from GitHub, so pip fails
  # with HTTP 404 on every Ubuntu release. Its only change over the PyPI release
  # python-xlib 0.33 made the three RANDR error classes derive from XError;
  # selkies itself uses Xlib for display/xfixes/xtest only. Drop the URL
  # requirement here and install the PyPI release plus that fix below.
  sed -i '/python-xlib @ https:\/\/github.com\/selkies-project\/python-xlib/d' pyproject.toml && \
  ! grep -q 'selkies-project/python-xlib' pyproject.toml && \
  UBUNTU_VERSION="$(. /etc/os-release && echo ${VERSION_ID})" && \
  if [ "$(echo "${UBUNTU_VERSION}" | cut -d. -f1)" -lt 24 ]; then \
    echo "**** Ubuntu ${UBUNTU_VERSION}: removing xkbcommon dependency (not compatible) ****" && \
    sed -i '/xkbcommon/d' pyproject.toml; \
  fi && \
  echo "**** install PyAV build tools (all versions) ****" && \
  apt-get update && \
  apt-get install -y --no-install-recommends \
    build-essential python3-dev pkg-config cython3 \
    ffmpeg \
    libavcodec-dev libavdevice-dev libavfilter-dev libavformat-dev \
    libavutil-dev libswresample-dev libswscale-dev libva-dev && \
  if ! ffmpeg -version 2>/dev/null | head -n 1 | grep -q "ffmpeg version 7"; then \
    echo "**** build FFmpeg 7 for PyAV ****" && \
    apt-get update && \
    apt-get install -y --no-install-recommends \
      yasm nasm libssl-dev zlib1g-dev && \
    SELKIES_DIR="$(pwd)" && \
    cd /tmp && \
    curl -fsSL https://ffmpeg.org/releases/ffmpeg-7.0.2.tar.xz | tar -xJ && \
    cd ffmpeg-7.0.2 && \
    ./configure --prefix=/usr/local --enable-shared --disable-static --disable-debug --disable-doc --enable-vaapi && \
    make -j"$(nproc)" && \
    make install && \
    ldconfig && \
    cd "${SELKIES_DIR}" && \
    rm -rf /var/lib/apt/lists/*; \
  fi && \
  python3 -m venv --system-site-packages /opt/selkies-env && \
  echo "**** install python-xlib 0.33 from PyPI (the selkies fork was deleted) ****" && \
  /opt/selkies-env/bin/pip install "python-xlib==0.33" && \
  XLIB_RANDR="$(/opt/selkies-env/bin/python3 -c 'import Xlib.ext.randr as m; print(m.__file__)')" && \
  # The PyPI files use CRLF line endings; keep them intact while re-applying the
  # fork's change (BadRR*Error classes derive from Xlib.error.XError).
  { grep -q '^from Xlib\.error import XError' "${XLIB_RANDR}" || \
    sed -i 's/^\(from Xlib\.protocol import rq\)\(\r\{0,1\}\)$/\1\2\nfrom Xlib.error import XError\2/' "${XLIB_RANDR}"; } && \
  sed -i 's/^class \(BadRR[A-Za-z]*Error\)(Exception): pass\(\r\{0,1\}\)$/class \1(XError): pass\2/' "${XLIB_RANDR}" && \
  /opt/selkies-env/bin/python3 -c 'from Xlib.ext import randr; from Xlib.error import XError; assert all(issubclass(c, XError) for c in (randr.BadRROutputError, randr.BadRRCrtcError, randr.BadRRModeError)); from Xlib import display, X, XK; from Xlib.ext import xfixes, xtest'

# Cache the FFmpeg build independently of Python wheel selection.
# PyPI removed both 2.0.0 releases. Keep the custom amd64 capture wheels.
RUN cd "/tmp/selkies-${SELKIES_COMMIT}" && \
  export PKG_CONFIG_PATH="/usr/local/lib/$(dpkg-architecture -qDEB_HOST_MULTIARCH)/pkgconfig:/usr/local/lib/pkgconfig:/usr/local/lib64/pkgconfig:/usr/lib/$(dpkg-architecture -qDEB_HOST_MULTIARCH)/pkgconfig:/usr/lib/pkgconfig" && \
  UBUNTU_VERSION="$(. /etc/os-release && echo "${VERSION_ID}")" && \
  PIXEL_VERSION=2.0.0 && \
  if [ "$(dpkg --print-architecture)" = arm64 ]; then PIXEL_VERSION=2.2.3; fi && \
  if [ "${UBUNTU_VERSION}" = "22.04" ]; then \
    if [ "$(dpkg --print-architecture)" = "arm64" ]; then \
      # pixelflux 1.6.0 only exists as the vendored x86_64 wheel; arm64 keeps
      # the last Jammy-compatible PyPI build, still served by its hashed URL.
      curl -fL --retry 3 -o /tmp/pixelflux/pixelflux-1.4.7-cp310-cp310-manylinux_2_28_aarch64.whl \
        "https://files.pythonhosted.org/packages/4f/6e/832ed1b22373e0a1b80826b5dab8d38634a7f4db2bf7254b0aaea4dfe928/pixelflux-1.4.7-cp310-cp310-manylinux_2_28_aarch64.whl" && \
      echo "650ba1dbfafceb8b64ebdbee7e935928a705c341e7bc2336b6c9942bc4b7bcd3  /tmp/pixelflux/pixelflux-1.4.7-cp310-cp310-manylinux_2_28_aarch64.whl" | sha256sum -c - && \
      PIXEL_VERSION=1.4.7; \
    else \
      PIXEL_VERSION=1.6.0; \
    fi; \
  fi && \
  printf '%s\n' "pcmflux==2.2.1" "pixelflux==${PIXEL_VERSION}" > /tmp/selkies-constraints.txt && \
  if [ "${UBUNTU_VERSION}" != "26.04" ]; then \
    echo "av==14.4.0" >> /tmp/selkies-constraints.txt; \
  fi && \
  /opt/selkies-env/bin/pip install -c /tmp/selkies-constraints.txt --find-links /tmp/pixelflux . && \
  /opt/selkies-env/bin/pip install setuptools && \
  if [ "$(dpkg --print-architecture)" = "amd64" ] && [ "${UBUNTU_VERSION}" = "22.04" ]; then \
    PIXELFLUX_WHL="/tmp/pixelflux/pixelflux-1.6.0-cp310-cp310-linux_x86_64.whl" && \
    test -f "${PIXELFLUX_WHL}" && \
    echo "Installing pixelflux from local wheel for Ubuntu 22.04: ${PIXELFLUX_WHL}" && \
    /opt/selkies-env/bin/pip install --force-reinstall "${PIXELFLUX_WHL}"; \
  elif [ "$(dpkg --print-architecture)" = "amd64" ] && [ "${UBUNTU_VERSION}" = "24.04" ]; then \
    # X11 and Mesa D3D12 VA-API cannot safely share Intel's Windows UMD in \
    # Pixelflux. This Python 3.12 wheel extends the isolated FFmpeg encoder to \
    # accept X11 BGRA capture frames and performs upload, BGRA->NV12 conversion \
    # and H.264 compression on the Intel GPU. \
    PIXELFLUX_WHL="/tmp/pixelflux/pixelflux-2.0.0-cp312-cp312-linux_x86_64.whl" && \
    test -f "${PIXELFLUX_WHL}" && \
    echo "dd7236460a675c679780ca4af6c107848f255c76de1f735930fa4dc79227fdcc  ${PIXELFLUX_WHL}" | sha256sum -c - && \
    echo "Installing isolated X11 VA-API pixelflux wheel for Ubuntu 24.04: ${PIXELFLUX_WHL}" && \
    /opt/selkies-env/bin/pip install --no-deps --force-reinstall "${PIXELFLUX_WHL}"; \
  elif [ "$(dpkg --print-architecture)" = "amd64" ] && [ "${UBUNTU_VERSION}" = "26.04" ]; then \
    # Pixelflux 2.0 upstream uses INT_MAX as VA-API's GOP size. FFmpeg then \
    # emits log2_max_frame_num_minus4=27 although H.264 permits at most 12, \
    # and Edge/WebCodecs rejects the first chunk. This wheel is built from \
    # the pinned source with GOP capped at 65535 and one slice, against the \
    # system FFmpeg 8 ABI. Intel WSL VA-API runs in a dedicated FFmpeg child \
    # so its D3D12 video state cannot corrupt the OpenGL compositor process. \
    PIXELFLUX_WHL="/tmp/pixelflux/pixelflux-2.0.0-cp314-cp314-linux_x86_64.whl" && \
    test -f "${PIXELFLUX_WHL}" && \
    echo "6a50fc2fb13c1e3a4b0c4023fff16efb69d2533e5e76ab6cb61cecdb3ba86bb3  ${PIXELFLUX_WHL}" | sha256sum -c - && \
    echo "Installing H.264-compliant pixelflux wheel for Ubuntu 26.04: ${PIXELFLUX_WHL}" && \
    /opt/selkies-env/bin/pip install --no-deps --force-reinstall "${PIXELFLUX_WHL}"; \
  elif [ "$(dpkg --print-architecture)" = "arm64" ] && [ "${UBUNTU_VERSION}" = "22.04" ]; then \
    PIXELFLUX_WHL="/tmp/pixelflux-1.4.7-cp310-cp310-manylinux_2_28_aarch64.whl" && \
    PIXELFLUX_URL="https://files.pythonhosted.org/packages/4f/6e/832ed1b22373e0a1b80826b5dab8d38634a7f4db2bf7254b0aaea4dfe928/$(basename "${PIXELFLUX_WHL}")" && \
    PIXELFLUX_SHA256="650ba1dbfafceb8b64ebdbee7e935928a705c341e7bc2336b6c9942bc4b7bcd3" && \
    echo "Installing Jammy-compatible pixelflux wheel for Ubuntu 22.04 arm64: ${PIXELFLUX_WHL}" && \
    curl -fL --retry 3 -o "${PIXELFLUX_WHL}" "${PIXELFLUX_URL}" && \
    echo "${PIXELFLUX_SHA256}  ${PIXELFLUX_WHL}" | sha256sum -c - && \
    /opt/selkies-env/bin/pip install --no-deps --force-reinstall "${PIXELFLUX_WHL}" && \
    /opt/selkies-env/bin/python3 -c 'import pixelflux; capture = pixelflux.ScreenCapture(); assert capture._module'; \
  elif [ "$(dpkg --print-architecture)" = "amd64" ]; then \
    echo "Warning: Unknown Ubuntu version ${UBUNTU_VERSION}; skipping local pixelflux wheel install"; \
  else \
    echo "Skipping local pixelflux wheel install on $(dpkg --print-architecture); default pip resolution will be used"; \
  fi && \
  echo "**** install selkies interposer ****" && \
  cd addons/js-interposer && \
  gcc -shared -fPIC -ldl -o selkies_joystick_interposer.so joystick_interposer.c && \
  mv selkies_joystick_interposer.so /usr/lib/selkies_joystick_interposer.so && \
  echo "**** install selkies fake udev ****" && \
  cd ../fake-udev && \
  make && \
  mkdir /opt/lib && \
  mv libudev.so.1.0.0-fake /opt/lib/ && \
  echo "**** add icon ****" && \
  mkdir -p /usr/share/selkies/www && \
  curl --retry 8 --retry-delay 10 --retry-all-errors --connect-timeout 30 --speed-limit 1024 --speed-time 60 -o /usr/share/selkies/www/icon.png \
    https://raw.githubusercontent.com/linuxserver/docker-templates/master/linuxserver.io/img/selkies-logo.png && \
  curl --retry 8 --retry-delay 10 --retry-all-errors --connect-timeout 30 --speed-limit 1024 --speed-time 60 -o /usr/share/selkies/www/favicon.ico \
    https://raw.githubusercontent.com/linuxserver/docker-templates/refs/heads/master/linuxserver.io/img/selkies-icon.ico && \
  echo "**** create selkies wrapper script ****" && \
  echo '#!/bin/bash' > /usr/local/bin/selkies && \
  echo 'exec /opt/selkies-env/bin/python3 -m selkies "$@"' >> /usr/local/bin/selkies && \
  chmod +x /usr/local/bin/selkies && \
  echo "**** patch selkies wl-paste subprocess leak (Ubuntu 26.04+ only) ****" && \
  UBUNTU_VERSION="$(. /etc/os-release && echo ${VERSION_ID})" && \
  if [ "$(echo "${UBUNTU_VERSION}" | cut -d. -f1)" -ge 26 ]; then \
    /opt/selkies-env/bin/python3 /tmp/patch-selkies-wl-paste-leak-apply.py; \
  else \
    echo "Skipping wl-paste patch on Ubuntu ${UBUNTU_VERSION}"; \
  fi && \
  rm -rf /tmp/*

# Step 3: System configuration and tools
RUN \
  echo "**** openbox tweaks ****" && \
  sed -i \
    -e 's/NLIMC/NLMC/g' \
    -e '/debian-menu/d' \
    -e 's|</applications>|  <application class="*"><maximized>yes</maximized></application>\n</applications>|' \
    -e 's|</keyboard>|  <keybind key="C-S-d"><action name="ToggleDecorations"/></keybind>\n</keyboard>|' \
    -e 's|<number>4</number>|<number>1</number>|' \
    /etc/xdg/openbox/rc.xml && \
  sed -i 's/--startup/--replace --startup/g' /usr/bin/openbox-session && \
  echo "**** user perms ****" && \
  sed -e 's/%sudo	ALL=(ALL:ALL) ALL/%sudo ALL=(ALL:ALL) NOPASSWD: ALL/g' -i /etc/sudoers && \
  echo "**** proot-apps ****" && \
  mkdir /proot-apps/ && \
  curl -L https://github.com/linuxserver/proot-apps/releases/download/${PROOT_APPS_VERSION}/proot-apps-${PROOT_ARCH}.tar.gz \
    | tar -xzf - -C /proot-apps/ && \
  echo "${PROOT_APPS_VERSION}" > /proot-apps/pversion && \
  echo "**** dind support ****" && \
  useradd -U dockremap && \
  usermod -G dockremap dockremap && \
  echo 'dockremap:165536:65536' >> /etc/subuid && \
  echo 'dockremap:165536:65536' >> /etc/subgid && \
  curl --retry 8 --retry-delay 10 --retry-all-errors --connect-timeout 30 --speed-limit 1024 --speed-time 60 -o /usr/local/bin/dind -L \
    https://raw.githubusercontent.com/moby/moby/master/hack/dind && \
  chmod +x /usr/local/bin/dind && \
  echo 'hosts: files dns' > /etc/nsswitch.conf && \
  groupadd -f docker && \
echo "**** install VirtualGL ****" && \
  cd /tmp && VIRTUALGL_VERSION="$(echo ${VIRTUALGL_VERSION} | sed 's/[^0-9\.\-]*//g')" && \
  if [ "$(dpkg --print-architecture)" = "amd64" ]; then \
    dpkg --add-architecture i386 && \
    apt-get update && \
    curl --retry 8 --retry-delay 10 --retry-all-errors --connect-timeout 30 --speed-limit 1024 --speed-time 60 -fsSL -O "https://github.com/VirtualGL/virtualgl/releases/download/${VIRTUALGL_VERSION}/virtualgl_${VIRTUALGL_VERSION}_amd64.deb" && \
    curl --retry 8 --retry-delay 10 --retry-all-errors --connect-timeout 30 --speed-limit 1024 --speed-time 60 -fsSL -O "https://github.com/VirtualGL/virtualgl/releases/download/${VIRTUALGL_VERSION}/virtualgl32_${VIRTUALGL_VERSION}_amd64.deb" && \
    apt-get install -y --no-install-recommends "./virtualgl_${VIRTUALGL_VERSION}_amd64.deb" "./virtualgl32_${VIRTUALGL_VERSION}_amd64.deb" && \
    rm -f "virtualgl_${VIRTUALGL_VERSION}_amd64.deb" "virtualgl32_${VIRTUALGL_VERSION}_amd64.deb" && \
    chmod -f u+s /usr/lib/libvglfaker.so /usr/lib/libvglfaker-nodl.so /usr/lib/libvglfaker-opencl.so /usr/lib/libdlfaker.so /usr/lib/libgefaker.so 2>/dev/null || true && \
    chmod -f u+s /usr/lib32/libvglfaker.so /usr/lib32/libvglfaker-nodl.so /usr/lib32/libvglfaker-opencl.so /usr/lib32/libdlfaker.so /usr/lib32/libgefaker.so 2>/dev/null || true && \
    chmod -f u+s /usr/lib/i386-linux-gnu/libvglfaker.so /usr/lib/i386-linux-gnu/libvglfaker-nodl.so /usr/lib/i386-linux-gnu/libvglfaker-opencl.so /usr/lib/i386-linux-gnu/libdlfaker.so /usr/lib/i386-linux-gnu/libgefaker.so 2>/dev/null || true; \
  elif [ "$(dpkg --print-architecture)" = "arm64" ]; then \
    curl --retry 8 --retry-delay 10 --retry-all-errors --connect-timeout 30 --speed-limit 1024 --speed-time 60 -fsSL -O "https://github.com/VirtualGL/virtualgl/releases/download/${VIRTUALGL_VERSION}/virtualgl_${VIRTUALGL_VERSION}_arm64.deb" && \
    apt-get update && apt-get install -y --no-install-recommends ./virtualgl_${VIRTUALGL_VERSION}_arm64.deb && \
    rm -f "virtualgl_${VIRTUALGL_VERSION}_arm64.deb" && \
    chmod -f u+s /usr/lib/libvglfaker.so /usr/lib/libvglfaker-nodl.so /usr/lib/libdlfaker.so /usr/lib/libgefaker.so 2>/dev/null || true; \
  fi && \
  echo "**** configure OpenCL and EGL for NVIDIA ****" && \
  mkdir -pm755 /etc/OpenCL/vendors && echo "libnvidia-opencl.so.1" > /etc/OpenCL/vendors/nvidia.icd && \
  mkdir -pm755 /usr/share/glvnd/egl_vendor.d/ && echo '{\n\
    "file_format_version" : "1.0.0",\n\
    "ICD": {\n\
        "library_path": "libEGL_nvidia.so.0"\n\
    }\n\
}' > /usr/share/glvnd/egl_vendor.d/10_nvidia.json && \
  echo "/usr/local/nvidia/lib" >> /etc/ld.so.conf.d/nvidia.conf && \
  echo "/usr/local/nvidia/lib64" >> /etc/ld.so.conf.d/nvidia.conf && \
  apt-get clean && \
  rm -rf /var/lib/apt/lists/* /tmp/*

# Step 5: Install libva, locales, and theme
ARG LIBVA_DEB_URL
ARG LIBVA_DEB_URL_ARM64
ARG LIBVA_DEB_URL_JAMMY
ARG LIBVA_LIBDIR
RUN \
  UBUNTU_VERSION="$(. /etc/os-release && echo ${VERSION_ID})" && \
  UBUNTU_MAJOR="$(echo "${UBUNTU_VERSION}" | cut -d. -f1)" && \
  ARCH_CUR="$(dpkg --print-architecture)" && \
  LIBVA_TARGET_LIBDIR="${LIBVA_LIBDIR}" && \
  if [ "${ARCH_CUR}" = "arm64" ] && [ "${LIBVA_TARGET_LIBDIR}" = "/usr/lib/x86_64-linux-gnu" ]; then \
    LIBVA_TARGET_LIBDIR="/usr/lib/aarch64-linux-gnu"; \
  fi && \
  if [ "${UBUNTU_VERSION}" = "24.04" ] && [ "${ARCH_CUR}" = "amd64" ] && [ -n "${LIBVA_DEB_URL}" ]; then \
    echo "**** libva hack (Ubuntu ${UBUNTU_VERSION}) ****" && \
    mkdir /tmp/libva && \
    curl --retry 8 --retry-delay 10 --retry-all-errors --connect-timeout 30 --speed-limit 1024 --speed-time 60 -o /tmp/libva/libva.deb -L "${LIBVA_DEB_URL}" && \
    cd /tmp/libva && \
    ar x libva.deb && \
    tar xf data.tar.zst && \
    if ls "usr/lib/${LIBVA_TARGET_LIBDIR#/usr/lib/}/libva.so.2"* >/dev/null 2>&1; then \
      rm -f ${LIBVA_TARGET_LIBDIR}/libva.so.2* && \
      cp -a usr/lib/${LIBVA_TARGET_LIBDIR#/usr/lib/}/libva.so.2* ${LIBVA_TARGET_LIBDIR}/; \
    else \
      echo "**** libva hack skipped (libva.so.2 not found in ${LIBVA_TARGET_LIBDIR}) ****"; \
    fi; \
  elif [ "${UBUNTU_VERSION}" = "24.04" ] && [ "${ARCH_CUR}" = "arm64" ] && [ -n "${LIBVA_DEB_URL_ARM64}" ]; then \
    echo "**** libva hack (Ubuntu ${UBUNTU_VERSION}, arm64) ****" && \
    mkdir /tmp/libva && \
    curl --retry 8 --retry-delay 10 --retry-all-errors --connect-timeout 30 --speed-limit 1024 --speed-time 60 -o /tmp/libva/libva.deb -L "${LIBVA_DEB_URL_ARM64}" && \
    cd /tmp/libva && \
    ar x libva.deb && \
    tar xf data.tar.zst && \
    if ls "usr/lib/${LIBVA_TARGET_LIBDIR#/usr/lib/}/libva.so.2"* >/dev/null 2>&1; then \
      rm -f ${LIBVA_TARGET_LIBDIR}/libva.so.2* && \
      cp -a usr/lib/${LIBVA_TARGET_LIBDIR#/usr/lib/}/libva.so.2* ${LIBVA_TARGET_LIBDIR}/; \
    else \
      echo "**** libva hack skipped (libva.so.2 not found in ${LIBVA_TARGET_LIBDIR}) ****"; \
    fi; \
  elif [ "${UBUNTU_VERSION}" = "22.04" ] && [ "${ARCH_CUR}" = "amd64" ] && [ -n "${LIBVA_DEB_URL_JAMMY}" ]; then \
    echo "**** libva hack (Ubuntu ${UBUNTU_VERSION}, jammy-compatible override) ****" && \
    mkdir /tmp/libva && \
    curl --retry 8 --retry-delay 10 --retry-all-errors --connect-timeout 30 --speed-limit 1024 --speed-time 60 -o /tmp/libva/libva.deb -L "${LIBVA_DEB_URL_JAMMY}" && \
    cd /tmp/libva && \
    ar x libva.deb && \
    tar xf data.tar.zst && \
    if ls "usr/lib/${LIBVA_TARGET_LIBDIR#/usr/lib/}/libva.so.2"* >/dev/null 2>&1; then \
      rm -f ${LIBVA_TARGET_LIBDIR}/libva.so.2* && \
      cp -a usr/lib/${LIBVA_TARGET_LIBDIR#/usr/lib/}/libva.so.2* ${LIBVA_TARGET_LIBDIR}/; \
    else \
      echo "**** libva hack skipped (libva.so.2 not found in ${LIBVA_TARGET_LIBDIR}) ****"; \
    fi; \
  else \
    echo "**** skip libva hack on Ubuntu ${UBUNTU_VERSION} (use distro libva) ****"; \
  fi && \
  echo "**** locales ****" && \
  for LOCALE in $(curl -sL https://raw.githubusercontent.com/thelamer/lang-stash/master/langs); do \
    localedef -i $LOCALE -f UTF-8 $LOCALE.UTF-8; \
  done && \
  echo "**** theme ****" && \
  curl -s https://raw.githubusercontent.com/thelamer/lang-stash/master/theme.tar.gz \
    | tar xzvf - -C /usr/share/themes/Clearlooks/openbox-3/ && \
  rm -rf /tmp/*

# Step 6: Install CUDA NVRTC for WSL2 support (AMD64 only)
# Note: selkies-gstreamer has been removed. GPU encoding now uses pixelflux with VA-API/NVENC
RUN \
  echo "**** install CUDA NVRTC for WSL2 cudaconvert support (amd64 only) ****" && \
  ARCH_CUR=$(dpkg --print-architecture) && \
  if [ "${ARCH_CUR}" = "amd64" ]; then \
    UBUNTU_VERSION="$(. /etc/os-release && echo ${VERSION_ID})"; \
    UBUNTU_VERSION_NODOT=$(echo "${UBUNTU_VERSION}" | tr -d '.'); \
    CUDA_VERSION="12-6"; \
    CUDA_KEYRING_VERSION="1.1"; \
    if curl --retry 3 --retry-delay 10 --connect-timeout 30 --speed-limit 1024 --speed-time 60 -fsSL "https://developer.download.nvidia.com/compute/cuda/repos/ubuntu${UBUNTU_VERSION_NODOT}/x86_64/cuda-keyring_${CUDA_KEYRING_VERSION}-1_all.deb" -o /tmp/cuda-keyring.deb; then \
      dpkg -i /tmp/cuda-keyring.deb && rm -f /tmp/cuda-keyring.deb && \
      apt-get update && \
      if apt-cache show cuda-nvrtc-${CUDA_VERSION} >/dev/null 2>&1; then \
        apt-get install -y --no-install-recommends cuda-nvrtc-${CUDA_VERSION}; \
      else \
        echo "**** cuda-nvrtc-${CUDA_VERSION} unavailable for Ubuntu ${UBUNTU_VERSION}; skipping ****"; \
      fi && \
      rm -rf /var/lib/apt/lists/*; \
    else \
      echo "**** CUDA repo unavailable for Ubuntu ${UBUNTU_VERSION}; skipping CUDA NVRTC ****"; \
      rm -f /tmp/cuda-keyring.deb; \
    fi; \
  fi

# Step 8: Final cleanup
RUN \
  echo "**** cleanup ****" && \
  apt-get purge -y --autoremove python3-dev && \
  apt-get autoclean && \
  rm -rf /config/.cache /config/.npm /var/lib/apt/lists/* /var/tmp/* /tmp/*

# add local files - this will overwrite ubuntu-root files if conflicts exist
COPY ubuntu-root/ /

# Pixelflux 2.0 recognises NVENC only through an NVIDIA DRM render node, which
# WSL2 never provides (the GPU is /dev/dxg plus CUDA), and the WSL libcuda lacks
# two CUDA/EGL interop symbols it resolves up front. svc-selkies preloads this
# shim into the nvidia-wsl Selkies process; the source explains the mechanism.
# The self-test runs against paths that need not exist in the build sandbox.
RUN if [ "$(dpkg --print-architecture)" = "amd64" ] && [ -f /usr/local/src/pixelflux-nvenc-wsl.c ]; then \
      gcc -shared -fPIC -O2 -Wall -Wextra \
        -o /usr/local/lib/pixelflux-nvenc-wsl.so /usr/local/src/pixelflux-nvenc-wsl.c -ldl && \
      chmod 755 /usr/local/lib/pixelflux-nvenc-wsl.so && \
      test "$(LD_PRELOAD=/usr/local/lib/pixelflux-nvenc-wsl.so PIXELFLUX_NVENC_WSL_NODE=renderD128 \
              readlink /sys/class/drm/renderD128/device/driver)" = "../../../bus/pci/drivers/nvidia" && \
      ! LD_PRELOAD=/usr/local/lib/pixelflux-nvenc-wsl.so PIXELFLUX_NVENC_WSL_NODE=renderD128 \
          readlink /sys/class/drm/renderD250/device/driver >/dev/null 2>&1 && \
      LD_PRELOAD=/usr/local/lib/pixelflux-nvenc-wsl.so PIXELFLUX_NVENC_WSL_NODE=renderD128 \
        python3 -c 'import ctypes; assert ctypes.CDLL(None).cuGraphicsEGLRegisterImage() == 801' && \
      LD_PRELOAD=/usr/local/lib/pixelflux-nvenc-wsl.so \
        python3 -c 'import ctypes; assert not hasattr(ctypes.CDLL(None), "cuGraphicsEGLRegisterImage")'; \
    fi

# A streamed framebuffer has no physical LCD subpixel order.  Ubuntu enables
# RGB subpixel antialiasing by default, which becomes coloured fringes after
# RGBA capture and H.264 4:2:0 conversion.  Keep grayscale antialiasing while
# leaving the desktop compositor and applications on their GPU backends.
RUN ln -sfn /usr/share/fontconfig/conf.avail/10-sub-pixel-none.conf \
      /etc/fonts/conf.d/10-sub-pixel-rgb.conf && \
    fc-cache -f

# selkies-gstreamer is no longer used; websockets 15.x patch is not needed
COPY --from=frontend /buildout /usr/share/selkies
COPY --from=xvfb-builder /build-out/ /
COPY --from=wsl-vaapi-legacy-stage /legacy-out/ /opt/wsl-vaapi-legacy/
COPY --from=wsl-vaapi-stage /vaapi-out/ /opt/wsl-vaapi/
COPY --from=wsl-vaapi-stage /compat-out/ /usr/local/lib/
COPY --from=wsl-d3d12-mesa-stage /mesa-out/ /

# Apply Safari keyboard input patch for Selkies web UIs
RUN if [ -f /usr/local/bin/patch-selkies-safari-keyboard.py ]; then \
      chmod +x /usr/local/bin/patch-selkies-safari-keyboard.py && \
      python3 /usr/local/bin/patch-selkies-safari-keyboard.py; \
    fi

# Edge/Chrome should decode streamed H.264 frames on the host GPU. Upstream
# currently requests prefer-software for its WebCodecs VideoDecoder objects.
RUN if [ -f /usr/local/bin/patch-selkies-hardware-decode.py ]; then \
      chmod +x /usr/local/bin/patch-selkies-hardware-decode.py && \
      python3 /usr/local/bin/patch-selkies-hardware-decode.py; \
    fi

# WSL ships nvidia-smi even on Intel-only systems. GPUtil must not parse its
# non-zero error output as a GPU record, otherwise every data WebSocket closes.
RUN if [ -f /usr/local/bin/patch-gputil-nvidia-smi-exit.py ]; then \
      chmod +x /usr/local/bin/patch-gputil-nvidia-smi-exit.py && \
      /opt/selkies-env/bin/python3 /usr/local/bin/patch-gputil-nvidia-smi-exit.py; \
    fi

# Patch Selkies frontend assets so primary clients fit scaled streams to the viewport
# and remove the legacy HTML-injected workaround from older builds
RUN if [ -f /usr/local/bin/patch-selkies-stream-scale-ui.py ]; then \
      chmod +x /usr/local/bin/patch-selkies-stream-scale-ui.py && \
      python3 /usr/local/bin/patch-selkies-stream-scale-ui.py; \
    fi

# Apply VRAM/RAM leak fix for pixelflux ScreenCapture
# Ensures destroy_screen_capture_module() is called explicitly after stop_capture()
# to immediately free GPU resources (NVENC sessions, buffers) instead of relying on __del__
RUN if [ -f /usr/local/bin/patch-selkies-vram-leak.py ]; then \
      chmod +x /usr/local/bin/patch-selkies-vram-leak.py && \
      /opt/selkies-env/bin/python3 /usr/local/bin/patch-selkies-vram-leak.py; \
    fi

# Apply STREAM_SCALE support: scale browser-reported resolution by STREAM_SCALE env var
# Allows low-bandwidth streaming without affecting DPI or application scaling
RUN if [ -f /usr/local/bin/patch-selkies-stream-scale.py ]; then \
      chmod +x /usr/local/bin/patch-selkies-stream-scale.py && \
      /opt/selkies-env/bin/python3 /usr/local/bin/patch-selkies-stream-scale.py; \
    fi

# Adapt the pinned selkies to the pixelflux 2.x API (enables NVENC on Wayland).
# The resize-stability patch below extends the hardware-policy block installed
# here, so this compatibility layer must be applied first.
RUN if [ -f /usr/local/bin/patch-selkies-pixelflux2.py ]; then \
      chmod +x /usr/local/bin/patch-selkies-pixelflux2.py && \
      /opt/selkies-env/bin/python3 /usr/local/bin/patch-selkies-pixelflux2.py; \
    fi

# Adapt the pinned selkies to pcmflux 2.x (pcmflux 1.x is gone from PyPI):
# plain-callable AudioFrame callbacks, strict bool settings, and the header
# that 2.x would add in front of each Opus frame is switched off because
# selkies adds its own on the WebSocket path and WebRTC needs raw Opus.
RUN if [ -f /usr/local/bin/patch-selkies-pcmflux2.py ]; then \
      chmod +x /usr/local/bin/patch-selkies-pcmflux2.py && \
      /opt/selkies-env/bin/python3 /usr/local/bin/patch-selkies-pcmflux2.py && \
      /opt/selkies-env/bin/python3 -m py_compile \
        /opt/selkies-env/lib/python3*/site-packages/selkies/selkies.py \
        /opt/selkies-env/lib/python3*/site-packages/selkies/media_pipeline.py && \
      /opt/selkies-env/bin/python3 -c 'import pcmflux; assert not hasattr(pcmflux, "AudioChunkCallback"); s = pcmflux.AudioCaptureSettings(); s.omit_audio_header = True'; \
    fi

# Ignore tiny viewport-size jitter. Recreating the in-process VA-API encoder
# for a 1-8 px browser chrome/fractional-scaling change can crash Intel's WSL
# D3D12 video UMD and take the parent Wayland compositor down with it.
RUN if [ -f /usr/local/bin/patch-selkies-resize-stability.py ]; then \
      chmod +x /usr/local/bin/patch-selkies-resize-stability.py && \
      /opt/selkies-env/bin/python3 /usr/local/bin/patch-selkies-resize-stability.py; \
    fi

# Keep the vendor pixelflux wheel intact for native/NVIDIA/AMD profiles and
# prepare an Intel WSL variant whose H.264 output Chromium can consume.
RUN if [ -f /usr/local/bin/patch-pixelflux-intel-wsl-slices.py ]; then \
      chmod +x /usr/local/bin/patch-pixelflux-intel-wsl-slices.py && \
      /opt/selkies-env/bin/python3 /usr/local/bin/patch-pixelflux-intel-wsl-slices.py; \
    fi

# Build selkies' Wayland keysym->scancode table from the session's XKB layout
# instead of a hard-coded "us" (fixes Shift+2 -> '*' etc. on jp layouts).
RUN if [ -f /usr/local/bin/patch-selkies-wayland-keymap.py ]; then \
      chmod +x /usr/local/bin/patch-selkies-wayland-keymap.py && \
      /opt/selkies-env/bin/python3 /usr/local/bin/patch-selkies-wayland-keymap.py; \
    fi

# Connection-scoped monitors belong to the shared image. GPU polling
# is opt-in and independent of NVENC/NVDEC.
COPY --chmod=755 ubuntu-root/usr/local/bin/patch-selkies-gpu-stats.py /usr/local/bin/patch-selkies-gpu-stats.py
RUN /opt/selkies-env/bin/python3 /usr/local/bin/patch-selkies-gpu-stats.py && \
    grep -q 'Connection-scoped Selkies monitors' /opt/selkies-env/lib/python*/site-packages/selkies/selkies.py
ENV SELKIES_GPU_STATS=false
LABEL io.webtop.selkies.monitors="connection"

# ports and volumes
EXPOSE 3000 3001
VOLUME /config
###########################################
# Stage 8: Final webtop image
###########################################
FROM selkies-base
COPY --from=nvdec-driver /out/ /

# set version label
ARG VERSION
LABEL build_version="Linuxserver.io version:- ${VERSION}"
LABEL maintainer="thelamer"
ARG DEBIAN_FRONTEND="noninteractive"

# title
ENV TITLE="Ubuntu KDE" \
    NO_GAMEPAD=true

RUN \
  echo "**** add icon ****" && \
  curl --retry 8 --retry-delay 10 --retry-all-errors --connect-timeout 30 --speed-limit 1024 --speed-time 60 -o /usr/share/selkies/www/icon.png \
    https://raw.githubusercontent.com/linuxserver/docker-templates/master/linuxserver.io/img/webtop-logo.png && \
  echo "**** install packages ****" && \
  echo "**** -n: one apt-get update; on arm64 under QEMU a second update fails re-reading the cached PPA InRelease (getline ENOMEM) ****" && \
  add-apt-repository -n ppa:xtradeb/apps && \
  apt-get update && \
  KDE_OPTIONAL_PACKAGES="" && \
  if apt-cache show kubuntu-web-shortcuts >/dev/null 2>&1; then \
    KDE_OPTIONAL_PACKAGES="${KDE_OPTIONAL_PACKAGES} kubuntu-web-shortcuts"; \
  else \
    echo "**** kubuntu-web-shortcuts unavailable; skipping ****"; \
  fi && \
  if apt-cache show chromium-sandbox >/dev/null 2>&1; then \
    echo "**** chromium-sandbox: setuid helper so Chromium keeps its sandbox where user namespaces are denied ****" && \
    KDE_OPTIONAL_PACKAGES="${KDE_OPTIONAL_PACKAGES} chromium-sandbox"; \
  else \
    echo "**** chromium-sandbox unavailable; wrapped-chromium falls back to --no-sandbox where user namespaces are denied ****"; \
  fi && \
  DEBIAN_FRONTEND=noninteractive apt-get install --no-install-recommends -y \
    bc chromium dolphin gwenview kde-config-gtk-style kdialog kfind khotkeys \
    kio-extras knewstuff-dialog konsole ksystemstats kubuntu-settings-desktop \
    kubuntu-wallpapers ${KDE_OPTIONAL_PACKAGES} kwin-addons kwin-x11 kwrite \
    plasma-desktop plasma-workspace qml-module-qt-labs-platform systemsettings kubuntu-desktop && \
  if [ "$(dpkg --print-architecture)" = "amd64" ]; then \
    echo "**** install latest google-chrome (amd64) ****" && \
    cd /tmp && \
    curl --retry 8 --retry-delay 10 --retry-all-errors --connect-timeout 30 --speed-limit 1024 --speed-time 60 -fsSL -o google-chrome-stable.deb https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb && \
    apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install --no-install-recommends -y ./google-chrome-stable.deb && \
    rm -f /tmp/google-chrome-stable.deb; \
  fi && \
  echo "**** application tweaks ****" && \
  sed -i 's#^Exec=.*#Exec=/usr/local/bin/wrapped-chromium#g' \
    /usr/share/applications/chromium.desktop && \
  echo "**** kde tweaks ****" && \
  echo "**** fix: KDE Plasma 6 kbuildsycoca6 looks for applications.menu not plasma-applications.menu ****" && \
  if [ -f /etc/xdg/menus/plasma-applications.menu ] && [ ! -e /etc/xdg/menus/applications.menu ]; then \
    ln -sf /etc/xdg/menus/plasma-applications.menu /etc/xdg/menus/applications.menu; \
  fi && \
  TASKMANAGER_CONFIG=/usr/share/plasma/plasmoids/org.kde.plasma.taskmanager/contents/config/main.xml && \
  if [ -f "${TASKMANAGER_CONFIG}" ]; then \
    sed -i \
      's/applications:org.kde.discover.desktop,/applications:org.kde.konsole.desktop,/g' \
      "${TASKMANAGER_CONFIG}"; \
  else \
    echo "**** taskmanager config unavailable; skipping ****"; \
  fi && \
  echo "**** cleanup ****" && \
  apt-get autoclean && \
  rm -rf /config/.cache /config/.launchpadlib /var/lib/apt/lists/* /var/tmp/* /tmp/*

# Initialize bash-completion and command-not-found databases
# This ensures apt tab completion works properly
RUN apt-get update && \
    apt-get install -y apt-file command-not-found && \
    apt-file update && \
    /usr/lib/cnf-update-db && \
    # Disable docker-clean that prevents apt cache completion
    rm -f /etc/apt/apt.conf.d/docker-clean && \
    # Configure apt to keep cache files for completion
    mkdir -p /etc/apt/apt.conf.d && \
    echo 'Dir::Cache::pkgcache "/var/cache/apt/pkgcache.bin";' > /etc/apt/apt.conf.d/00-apt-cache-completion && \
    echo 'Dir::Cache::srcpkgcache "/var/cache/apt/srcpkgcache.bin";' >> /etc/apt/apt.conf.d/00-apt-cache-completion && \
    # Generate apt cache for package name completion
    apt-cache gencaches && \
    chmod 644 /var/cache/apt/*.bin && \
    # Verify cache files were created
    ls -la /var/cache/apt/*.bin
    
# add local files for KDE webtop
COPY kde-root/ /

# ---------------------------------------------------------------------------
# Desktop-wide fixes. Everything below is independent of the desktop user and
# of the user image's build arguments, so it belongs here and not in the user
# image (which used to re-copy or re-apply several of these so that a user
# image rebuild was enough).
# ---------------------------------------------------------------------------

# Make every later apt-get update cheap. deb-src and apt-file are enabled
# above, so each update fetched ~375 MB of indexes (7 Contents files of
# 40-60 MB each, 12 Sources, AppStream). Drop deb-src and stop fetching the
# Contents indexes by default; `apt-file update` still requests them explicitly.
RUN set -eux; \
  sed -i '/^deb-src /d' /etc/apt/sources.list; \
  for f in /etc/apt/sources.list.d/*.sources; do \
    [ -f "$f" ] && sed -i 's/^Types: deb deb-src$/Types: deb/' "$f"; \
  done; \
  printf '%s\n' 'Acquire::IndexTargets::deb::Contents-deb::DefaultEnabled "false";' \
    > /etc/apt/apt.conf.d/99-webtop-no-contents-index

# im-config (pulled in by kubuntu-desktop) logs through systemd-cat whenever the
# binary exists. There is no journald in the container, so every login shell
# printed "Failed to create stream fd: No such file or directory" three times
# via /etc/profile.d/im-config_wayland.sh. Only use systemd-cat when the journal
# stdout socket is actually present; otherwise im-config falls back to logger,
# which is silent without a syslog socket.
RUN set -eux; \
  if [ -f /usr/share/im-config/initializer ]; then \
    sed -i 's|^if \[ -e /usr/bin/systemd-cat \] ; then$|if [ -e /usr/bin/systemd-cat ] \&\& [ -S /run/systemd/journal/stdout ] ; then|' \
      /usr/share/im-config/initializer; \
  fi

# Browser launch wrappers. The maintained wrappers ship in ubuntu-root
# (/usr/local/bin/google-chrome-wrapped, /usr/local/bin/wrapped-chromium) and
# run the browsers with their own sandbox (setuid helper or user namespaces,
# --no-sandbox only as a reported fallback). This step routes every launch
# path through them and keeps that routing across package upgrades with dpkg
# post-invoke hooks; the user image reuses the hooks for per-user menu entries.
RUN <<'EOF'
set -eux

bash -n /usr/local/bin/google-chrome-wrapped /usr/local/bin/wrapped-chromium
grep -q 'intel-wsl|nvidia-wsl|amd-wsl' /usr/local/bin/google-chrome-wrapped
grep -q 'intel-wsl|nvidia-wsl|amd-wsl' /usr/local/bin/wrapped-chromium
grep -q -- '--ozone-platform=x11' /usr/local/bin/google-chrome-wrapped
grep -q -- '--ozone-platform=x11' /usr/local/bin/wrapped-chromium
grep -q 'chrome_sandbox_usable' /usr/local/bin/google-chrome-wrapped
grep -q 'chrome_sandbox_usable' /usr/local/bin/wrapped-chromium
if [ -x /usr/lib/chromium/chromium ] && ! [ -u /usr/lib/chromium/chrome-sandbox ]; then
  echo "chromium-sandbox is not installed; wrapped-chromium will fall back to --no-sandbox where user namespaces are denied" >&2
fi

ARCH="$(dpkg --print-architecture)"
if [ -x /usr/bin/chromium ]; then
  cat > /usr/local/bin/ensure-chromium-wrap <<'EOF_CHROMIUM'
#!/bin/bash
set -e

if [ -x /usr/bin/chromium ]; then
  printf '%s\n' '#!/bin/bash' 'exec /usr/local/bin/wrapped-chromium "$@"' > /usr/bin/chromium
  chmod 755 /usr/bin/chromium
fi

if [ -f /usr/share/applications/chromium.desktop ]; then
  sed -i -E 's#^Exec=.*#Exec=/usr/local/bin/wrapped-chromium#g' /usr/share/applications/chromium.desktop || true
fi

if [ -n "${USER_NAME:-}" ]; then
  USER_HOME="/home/${USER_NAME}"
  mkdir -p "${USER_HOME}/.local/share/applications"
  if [ -f /usr/share/applications/chromium.desktop ]; then
    cp /usr/share/applications/chromium.desktop "${USER_HOME}/.local/share/applications/chromium.desktop"
    sed -i -E 's#^Exec=.*#Exec=/usr/local/bin/wrapped-chromium#g' "${USER_HOME}/.local/share/applications/chromium.desktop" || true
    chown "${USER_UID:-0}:${USER_GID:-0}" "${USER_HOME}/.local/share/applications/chromium.desktop" || true
  fi
fi
EOF_CHROMIUM
  chmod 755 /usr/local/bin/ensure-chromium-wrap
  /usr/local/bin/ensure-chromium-wrap
  printf '%s\n' 'DPkg::Post-Invoke {"/usr/local/bin/ensure-chromium-wrap || true";};' \
    > /etc/apt/apt.conf.d/99-chromium-wrap
fi
if [ "${ARCH}" != "arm64" ]; then
  if [ -x /usr/bin/google-chrome-stable ]; then
    for chrome_bin in google-chrome-beta google-chrome-unstable; do
      if [ -x "/usr/bin/${chrome_bin}" ]; then
        printf '%s\n' '#!/bin/bash' 'exec /usr/local/bin/google-chrome-wrapped "$@"' \
          > "/usr/local/bin/${chrome_bin}-wrapped"
        chmod 755 "/usr/local/bin/${chrome_bin}-wrapped"
      fi
    done
    for desktop in /usr/share/applications/google-chrome*.desktop; do
      [ -f "$desktop" ] || continue
      sed -i -E 's#^Exec=/usr/bin/google-chrome-stable(.*)#Exec=/usr/local/bin/google-chrome-wrapped\1#g' "$desktop"
    done
    if [ -n "${USER_NAME:-}" ]; then
      USER_HOME="/home/${USER_NAME}"
      mkdir -p "${USER_HOME}/.local/share/applications"
      for desktop in /usr/share/applications/google-chrome*.desktop; do
        [ -f "$desktop" ] || continue
        base=$(basename "$desktop")
        cp "$desktop" "${USER_HOME}/.local/share/applications/$base"
        sed -i -E 's#^Exec=/usr/bin/google-chrome-stable(.*)#Exec=/usr/local/bin/google-chrome-wrapped\1#g' \
          "${USER_HOME}/.local/share/applications/$base"
        chown "${USER_UID:-0}:${USER_GID:-0}" "${USER_HOME}/.local/share/applications/$base"
      done
    fi
    cat > /usr/local/bin/ensure-google-chrome-wrap <<'EOF_CHROME'
#!/bin/bash
set -e

if [ -f /usr/share/applications/google-chrome.desktop ]; then
  sed -i -E 's#^Exec=/usr/bin/google-chrome-stable(.*)#Exec=/usr/local/bin/google-chrome-wrapped\1#g' /usr/share/applications/google-chrome.desktop || true
fi

if [ -n "${USER_NAME:-}" ]; then
  USER_HOME="/home/${USER_NAME}"
  mkdir -p "${USER_HOME}/.local/share/applications"
  if [ -f /usr/share/applications/google-chrome.desktop ]; then
    cp /usr/share/applications/google-chrome.desktop "${USER_HOME}/.local/share/applications/google-chrome.desktop"
    sed -i -E 's#^Exec=/usr/bin/google-chrome-stable(.*)#Exec=/usr/local/bin/google-chrome-wrapped\1#g' \
      "${USER_HOME}/.local/share/applications/google-chrome.desktop" || true
    chown "${USER_UID:-0}:${USER_GID:-0}" "${USER_HOME}/.local/share/applications/google-chrome.desktop" || true
  fi
fi

# Repoint the CLI entry points to the wrapper so terminal/taskbar/xdg-open
# launches also get the correct ozone platform (package updates recreate
# these symlinks pointing back at the raw launcher; this hook re-fixes them).
for _lnk in /usr/bin/google-chrome /usr/bin/google-chrome-stable; do
  if [ -e "${_lnk}" ] && [ "$(readlink -f "${_lnk}")" != /usr/local/bin/google-chrome-wrapped ]; then
    ln -sf /usr/local/bin/google-chrome-wrapped "${_lnk}"
  fi
done
EOF_CHROME
    chmod 755 /usr/local/bin/ensure-google-chrome-wrap
    /usr/local/bin/ensure-google-chrome-wrap
    printf '%s\n' 'DPkg::Post-Invoke {"/usr/local/bin/ensure-google-chrome-wrap || true";};' \
      > /etc/apt/apt.conf.d/99-google-chrome-wrap
  fi
fi
EOF

# WSL2 GPU compositing. KWin 6.6 asks gbm for SCANOUT|RENDERING buffers and
# Mesa's d3d12 driver refuses SCANOUT, so on WSL2 KWin could only ever fall back
# to QPainter. This tiny shim drops the flag (see the source for details);
# startwm_wayland.sh preloads it into the session on WSL2 hosts only.
# kwin_wayland carries cap_sys_nice, which makes glibc ignore LD_PRELOAD, so the
# capability is removed here -- realtime scheduling is not available to the
# compositor inside the container anyway.
RUN set -eux; \
  gcc -shared -fPIC -O2 -Wall -o /usr/local/lib/kwin-d3d12-noscanout.so /usr/local/src/kwin-d3d12-noscanout.c -ldl; \
  chmod 755 /usr/local/lib/kwin-d3d12-noscanout.so; \
  if [ -x /usr/bin/kwin_wayland ]; then setcap -r /usr/bin/kwin_wayland || true; fi

COPY glycin-bwrap-shim /usr/local/libexec/glycin-bwrap-shim
# Ubuntu 25.10+ gdk-pixbuf loads every image through glycin, whose loaders run
# in a bubblewrap sandbox. This container runs privileged (seccomp and AppArmor
# unconfined), and on a host with kernel.apparmor_restrict_unprivileged_userns=1
# an unconfined unprivileged process may create a user namespace but gets no
# capabilities in it: bwrap fails after the fact ("setting up uid map:
# Permission denied", "loopback: Failed RTM_NEWADDR"). glycin only falls back
# to running loaders unsandboxed when namespace creation itself is refused (as
# under Docker's default seccomp profile), so here every icon and PNG load
# fails and GTK applications (Eclipse-based IDEs, for example) abort in
# gtkiconhelper.c right after startup, before the main window appears. glycin has
# no switch to skip the sandbox, so divert bwrap and let the shim execute glycin
# loaders directly; every other bwrap caller still reaches the real binary.
# Verified with the IDE under Xvfb in a container started with
# --security-opt seccomp=unconfined --security-opt apparmor=unconfined.
RUN set -eux; \
  chmod 755 /usr/local/libexec/glycin-bwrap-shim; \
  bash -n /usr/local/libexec/glycin-bwrap-shim; \
  if dpkg -s glycin-loaders >/dev/null 2>&1 && [ -x /usr/bin/bwrap ] && [ ! -e /usr/bin/bwrap.distrib ]; then \
    dpkg-divert --local --rename --add /usr/bin/bwrap; \
    test -x /usr/bin/bwrap.distrib; \
    ln -sf /usr/local/libexec/glycin-bwrap-shim /usr/bin/bwrap; \
    # a non-glycin command is passed through to the real bwrap
    /usr/bin/bwrap --version | grep -q '^bubblewrap'; \
    # a glycin-style command line runs the loader directly with glycin's env
    LOADER_DIR="$(ls -d /usr/libexec/glycin-loaders/* | head -1)"; \
    printf '%s\n' '#!/bin/sh' 'printf "%s|%s|%s|%s\n" "$HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" "$*"' > "${LOADER_DIR}/.shim-selftest"; \
    chmod 755 "${LOADER_DIR}/.shim-selftest"; \
    OUT="$(HOME=/root /usr/bin/bwrap --unshare-all --die-with-parent --chdir / --ro-bind /usr /usr --dev /dev --tmpfs /tmp-home --tmpfs /tmp-run --clearenv --setenv HOME /tmp-home --setenv XDG_RUNTIME_DIR /tmp-run --setenv XDG_RUNTIME_DIR /run/user/0 --symlink /usr/lib64 /lib64 --ro-bind-try /etc/fonts/conf.d /etc/fonts/conf.d --bind-try /tmp/xc /tmp/xc --setenv XDG_CACHE_HOME /tmp/xc --seccomp 128 "${LOADER_DIR}/.shim-selftest" --dbus-fd 127)"; \
    rm -f "${LOADER_DIR}/.shim-selftest"; \
    test "${OUT}" = "/root|/tmp/xc|/run/user/0|--dbus-fd 127"; \
  else \
    echo "glycin-loaders not installed (or bwrap already diverted); keeping the distribution bwrap"; \
  fi

# WSL2 desktop integration shipped in ubuntu-root: Electron apps (VS Code) are
# presented through XWayland like Chrome by wsl-electron-x11 ("code" in
# /usr/local/bin shadows the package's /usr/bin/code; init-wsl-electron
# regenerates the menu overrides at every container start), svc-wsl-resume
# reports Windows sleep/resume (WSL_RESUME_RESTART=true restarts svc-selkies
# after resume), and idle dim / screen-off / auto-sleep / auto-lock are off by
# default (system-wide defaults, users can still override them). The s6 wiring
# of both services is declared under ubuntu-root/etc/s6-overlay. Generate the
# system-wide overrides once here and check that every piece is in place.
RUN set -eux; \
  /usr/local/bin/wsl-electron-desktop-overrides --system; \
  for f in /usr/local/bin/wsl-electron-x11 /usr/local/bin/wsl-electron-desktop-overrides /usr/local/bin/code \
           /usr/local/bin/wsl-resume-watchdog.sh /etc/s6-overlay/s6-rc.d/svc-wsl-resume/run \
           /etc/s6-overlay/s6-rc.d/init-wsl-electron/run; do \
    test -x "$f"; bash -n "$f"; \
  done; \
  test -f /etc/s6-overlay/s6-rc.d/user/contents.d/svc-wsl-resume; \
  test -f /etc/s6-overlay/s6-rc.d/user/contents.d/init-wsl-electron; \
  test -f /etc/s6-overlay/s6-rc.d/svc-wsl-resume/dependencies.d/svc-selkies; \
  test -f /etc/s6-overlay/s6-rc.d/init-wsl-electron/dependencies.d/init-config; \
  test -f /etc/s6-overlay/s6-rc.d/svc-de/dependencies.d/init-wsl-electron; \
  grep -q '^AutoSuspendAction=0' /etc/xdg/powerdevilrc; \
  grep -q '^Autolock=false' /etc/xdg/kscreenlockerrc; \
  grep -q 'GL_ARB_timer_query' /defaults/startwm_wayland.sh; \
  grep -q 'wsl-electron-desktop-overrides' /defaults/startwm_wayland.sh; \
  grep -q 'LIBGL_KOPPER_DISABLE=true' /defaults/startwm_wayland.sh; \
  grep -q 'LIBGL_KOPPER_DISABLE=true' /usr/local/bin/google-chrome-wrapped; \
  grep -q 'LIBGL_KOPPER_DISABLE=true' /usr/local/bin/wrapped-chromium; \
  grep -q 'LIBGL_KOPPER_DISABLE=true' /usr/local/bin/wsl-electron-x11; \
  grep -q 'XWAYLAND_NO_GLAMOR=1' /defaults/startwm_wayland.sh; \
  grep -q 'MESA_GL_VERSION_OVERRIDE' /usr/local/bin/google-chrome-wrapped; \
  grep -q 'MESA_GL_VERSION_OVERRIDE' /usr/local/bin/wrapped-chromium; \
  grep -q 'MESA_GL_VERSION_OVERRIDE' /usr/local/bin/wsl-electron-x11; \
  grep -q 'wsl_gpu_cache_guard' /usr/local/bin/google-chrome-wrapped; \
  test -r /usr/local/lib/wsl-gpu-cache-guard.sh; \
  test -r /etc/profile.d/wsl-gl.sh; \
  grep -q 'LookAndFeelPackage=org.kubuntu.desktop' /defaults/kdeglobals; \
  echo "WSL desktop fixes present"

# Container management tools (commit / flatten / stop). The user image only
# adds the desktop shortcuts that call them.
COPY container-actions/container-commit.sh /usr/local/bin/container-commit.sh
COPY container-actions/container-flatten.sh /usr/local/bin/container-flatten.sh
COPY container-actions/docker-flatten-lib.sh /usr/local/lib/docker-flatten-lib.sh
COPY container-actions/container-stop.sh /usr/local/bin/container-stop.sh
COPY container-actions/patch-docker-squash-oci.py /tmp/patch-docker-squash-oci.py
RUN set -eux; \
  python3 -m venv /opt/container-tools; \
  /opt/container-tools/bin/pip install --no-cache-dir docker-squash==1.2.2; \
  /opt/container-tools/bin/python3 /tmp/patch-docker-squash-oci.py; \
  rm -f /tmp/patch-docker-squash-oci.py; \
  chmod 755 /usr/local/bin/container-commit.sh /usr/local/bin/container-flatten.sh /usr/local/lib/docker-flatten-lib.sh /usr/local/bin/container-stop.sh

# ports and volumes
EXPOSE 3000
VOLUME /config

ENTRYPOINT ["/init"]
