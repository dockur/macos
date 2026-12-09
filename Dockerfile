# syntax=docker/dockerfile:1.19

FROM scratch AS base
COPY --from=qemux/qemu:7.50 / /

ARG VERSION_ARG="0.0"
ARG VERSION_VM_HIDE="2.0.0"
ARG VERSION_OPENCORE="1.0.7"
ARG VERSION_KVM_OPENCORE="0.7"
ARG VERSION_OSX_KVM="326053dd61f49375d5dfb28ee715d38b04b5cd8e"
ARG VERSION_REIMS="2026-12-07.abc5591"
ARG COMMIT_REIMS="abc5591f05303feed659d4236edfdef15c03aec7"
ARG SHA256_REIMS="b431cb281b5f7104262edf8044a01d556834ca9d2b2646344ef19e04d6207b8d"
ARG DEBIAN_SNAPSHOT="20260819T142328Z"

ARG REPO_OPENCORE="https://github.com/acidanthera/OpenCorePkg"
ARG REPO_VM_HIDE="https://github.com/Carnations-Botanica/VMHide"
ARG REPO_KVM_OPENCORE="https://github.com/LongQT-sea/OpenCore-ISO"
ARG REPO_OSX_KVM="https://raw.githubusercontent.com/kholia/OSX-KVM"
ARG REPO_REIMS="https://github.com/steelbrain/reims-vgpu"
ARG REPO_REIMS_RAW="https://raw.githubusercontent.com/steelbrain/reims-vgpu"

ARG DEBCONF_NOWARNINGS="yes"
ARG DEBIAN_FRONTEND="noninteractive"
ARG DEBCONF_NONINTERACTIVE_SEEN="true"

RUN <<EOF
  set -eu

  apt-get update
  apt-get --no-install-recommends -y install \
    xar \
    cpio \
    gzip \
    mtools \
    libbz2-1.0 \
    xmlstarlet \
    libva2 \
    libfdt1 \
    libgbm1 \
    libpulse0 \
    libslirp0 \
    libx11-6 \
    libcairo2 \
    libepoxy0 \
    libvulkan1 \
    libncursesw6 \
    libseccomp2 \
    libusb-1.0-0 \
    libasound2t64 \
    libgtk-3-0t64 \
    libpixman-1-0 \
    libxkbcommon0 \
    mesa-va-drivers \
    libglib2.0-0t64 \
    libgnutls30t64 \
    libpng16-16t64 \
    mesa-vulkan-drivers \
    libgdk-pixbuf-2.0-0 \
    libpipewire-0.3-0t64

  # Reims vGPU's QEMU needs SPICE server 0.16, from the base image's Debian Sid snapshot
  echo "deb [check-valid-until=no] https://snapshot.debian.org/archive/debian/${DEBIAN_SNAPSHOT}/ sid main" \
    > /etc/apt/sources.list.d/qemu-snapshot.list

  apt-get update
  apt-get --no-install-recommends -y -t sid install libspice-server1

  rm -f /etc/apt/sources.list.d/qemu-snapshot.list
  apt-get clean

  # Keep matching official RELEASE and DEBUG EFI trees so runtime can switch
  # between normal booting and OpenCore diagnostics without another image build.
  for build in RELEASE DEBUG; do
    flavour=$(printf '%s' "$build" | tr '[:upper:]' '[:lower:]')
    archive="/tmp/opencore-$flavour.zip"
    extract="/tmp/opencore-$flavour"

    wget "$REPO_OPENCORE/releases/download/$VERSION_OPENCORE/OpenCore-$VERSION_OPENCORE-$build.zip" \
      -O "$archive" -q --timeout=30

    unzip -q "$archive" 'X64/EFI/*' -d "$extract"
    mkdir -p "/opencore/$flavour"
    cp -a "$extract/X64/EFI" "/opencore/$flavour/EFI"

    [ -s "/opencore/$flavour/EFI/BOOT/BOOTx64.efi" ]
    [ -s "/opencore/$flavour/EFI/OC/OpenCore.efi" ]
  done

  # Extract macserial from the matching official release.
  unzip -p /tmp/opencore-release.zip Utilities/macserial/macserial.linux > /usr/local/bin/macserial
  chmod 755 /usr/local/bin/macserial
  printf '%s\n' "$VERSION_OPENCORE" > /opencore/version

  # Reims vGPU's release for Linux: its QEMU with the reims-graphics-pci
  # device, and reims-ctl, which checks the host for it.
  wget "$REPO_REIMS/releases/download/$VERSION_REIMS/reims-vgpu-$VERSION_REIMS-linux-x86_64.tar.gz" \
    -O /tmp/reims-vgpu.tar.gz -q --timeout=30

  echo "$SHA256_REIMS  /tmp/reims-vgpu.tar.gz" | sha256sum -c --quiet
  mkdir -p /opt/reims-vgpu
  tar -xzf /tmp/reims-vgpu.tar.gz -C /opt/reims-vgpu --strip-components=1 --no-same-owner

  # The device's option ROM, and the macOS drivers OpenCore loads for it, from
  # the commit the release was built from.
  for file in \
    "ebf34561fbf4e687dd957a3f67817345373dfc41697cc07295812fe7b92b65ec:firmware/prebuilt/ReimsGraphics.rom" \
    "fa8533d5ec06430f3ede502e6f9e739e9c8c3f6b6909c46d854effe6028cbc7f:guest/prebuilt/Graft.kext/Contents/Info.plist" \
    "04a1d44c0c80c20a71f3a662c46b56a1732b8134f095fb2ac57ec790f72baf72:guest/prebuilt/Graft.kext/Contents/MacOS/Graft" \
    "ae0dafd3b6c36c24d1c92467d8203d76360eb6e4f6ad5c496167a21033b2c209:guest/prebuilt/ReimsGraphics.kext/Contents/Info.plist" \
    "9b1f94b89952e73de49f6715431df0055a4c0987a356d3906198c4376fc21114:guest/prebuilt/ReimsGraphics.kext/Contents/MacOS/ReimsGraphics" \
    "7b78d915fab4d36e6cdb3f40aa2a6c1e7224f30158ee879af23451d2e6969992:guest/prebuilt/RgfxGate.kext/Contents/Info.plist" \
    "f51f5e85bc7f76d8e2c52e90013f226689a49b871fdece62b241dcfdb9d57300:guest/prebuilt/RgfxGate.kext/Contents/MacOS/RgfxGate"; do
    sum="${file%%:*}"
    path="/opt/reims-vgpu/${file#*:}"
    mkdir -p "$(dirname "$path")"
    wget "$REPO_REIMS_RAW/$COMMIT_REIMS/${file#*:}" -O "$path" -q --timeout=30
    echo "$sum  $path" | sha256sum -c --quiet
  done

  # Set version file
  echo "$VERSION_ARG" > /etc/version

  rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*
EOF

COPY --chmod=755 ./src /run/
COPY --chmod=755 ./assets /assets/

ADD --chmod=644 \
    $REPO_OSX_KVM/$VERSION_OSX_KVM/OVMF_CODE.fd \
    $REPO_OSX_KVM/$VERSION_OSX_KVM/OVMF_VARS.fd \
    $REPO_OSX_KVM/$VERSION_OSX_KVM/OVMF_VARS-1024x768.fd \
    $REPO_OSX_KVM/$VERSION_OSX_KVM/OVMF_VARS-1920x1080.fd /usr/share/OVMF/

ADD $REPO_VM_HIDE/releases/download/$VERSION_VM_HIDE/VMHide-$VERSION_VM_HIDE-RELEASE.zip /vmh.zip
ADD $REPO_KVM_OPENCORE/releases/download/v$VERSION_KVM_OPENCORE/LongQT-OpenCore-v$VERSION_KVM_OPENCORE.iso /opencore.iso

VOLUME /storage
EXPOSE 22 5900 8006

ENV VERSION="14"
ENV RAM_SIZE="4G"
ENV CPU_CORES="2"
ENV DISK_SIZE="64G"

ENTRYPOINT ["/usr/bin/tini", "-s", "/run/entry.sh"]
