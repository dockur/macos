#!/usr/bin/env bash
set -Eeuo pipefail

# Docker environment variables

: "${GPU:="N"}"         # GPU acceleration
: "${VGA:="vmware"}"    # VGA adapter
: "${DISPLAY:="web"}"   # Display type
: "${LOSSY:="N"}"       # Lossy VNC compression
: "${VNC_PORT:="5900"}" # VNC port

# Sanitize variables
VGA=$(strip "$VGA")
LOSSY=$(strip "$LOSSY")
DISPLAY=$(strip "$DISPLAY")
VNC_PORT=$(strip "$VNC_PORT")
WSS_SOCKET="${WSS_SOCKET:-$QEMU_DIR/vnc-ws.sock}"

VGA_DEVICE="${VGA%%,*}"
VGA_OPTIONS="${VGA#"$VGA_DEVICE"}"

case "${VGA_DEVICE,,}" in
  "std" | "vga" )
    VGA_DEVICE="VGA"
    VGA_ARG="-device" ;;
  "vmware" | "vmware-svga" )
    VGA_DEVICE="vmware-svga"
    VGA_ARG="-device" ;;
  "virtio" )
    VGA_DEVICE="virtio-vga"
    VGA_ARG="-device" ;;
  "virtio-"* )
    VGA_DEVICE="${VGA_DEVICE,,}"
    VGA_ARG="-device" ;;
  * )
    VGA_ARG="-vga" ;;
esac

VGA="${VGA_DEVICE}${VGA_OPTIONS}"
VGA_ARG+=" ${VGA}"

# QEMU accepts a VNC display number rather than a TCP port,
# so translate the configured port back to its :N display index.
port=$(( VNC_PORT - 5900 ))

LOSSY_OPT=""
enabled "$LOSSY" && LOSSY_OPT=",lossy=on"

# Preserve the historic :0 setting as an alias for the managed web display.
[[ "$DISPLAY" == ":0" ]] && DISPLAY="web"

case "${DISPLAY,,}" in

  "vnc" )
    DISPLAY_OPTS="-display vnc=:${port}${LOSSY_OPT} ${VGA_ARG}" ;;
  "web" )
    DISPLAY_OPTS="-display vnc=:${port},websocket=unix:${WSS_SOCKET}${LOSSY_OPT} ${VGA_ARG}" ;;
  "disabled" )
    DISPLAY_OPTS="-display none ${VGA_ARG}" ;;
  "none" )
    DISPLAY_OPTS="-display none -vga none" ;;
  *)
    DISPLAY_OPTS="-display ${DISPLAY} ${VGA_ARG}" ;;

esac

enabled "$GPU" || return 0

msg="Configuring Reims vGPU..."
enabled "$DEBUG" && echo "$msg"

REIMS_DIR="/opt/reims-vgpu"
REIMS_ROM="$REIMS_DIR/firmware/prebuilt/ReimsGraphics.rom"

checkReimsHost() {

  local line report
  local failed="N"

  # reims-ctl checks the host for the GPU: the kernel, KVM, udmabuf and a Vulkan device.
  # Its other lines describe an install of reims-ctl itself, which this image does not use.
  report=$("$REIMS_DIR/bin/reims-ctl" doctor < /dev/null 2>&1) || :
  enabled "$DEBUG" && printf '%s\n' "$report"

  while IFS= read -r line; do
    case "$line" in
      "FAIL kernel: "* | "FAIL /dev/kvm: "* | "FAIL /dev/udmabuf: "* | "FAIL vulkan: "* )
        error "${line#FAIL }"
        failed="Y" ;;
    esac
  done <<< "$report"

  enabled "$failed" && return 1
  return 0
}

if [ ! -d /dev/dri ]; then
  error "GPU acceleration was requested, but '/dev/dri' was not added to the devices section of your compose file."
  exit 72
fi

if [ ! -c /dev/udmabuf ]; then
  error "GPU acceleration was requested, but '/dev/udmabuf' was not added to the devices section of your compose file."
  error "The guest's memory reaches the GPU through it. If the host has none, load it with 'sudo modprobe udmabuf'."
  exit 72
fi

# Software Vulkan (lavapipe) does not count as hardware rendering: hidden from the
# Vulkan loader, a host whose GPU the container cannot see stops here.
: "${VK_LOADER_DRIVERS_DISABLE:="*lvp*"}"
export VK_LOADER_DRIVERS_DISABLE

if ! checkReimsHost; then
  error "GPU acceleration was requested, but this host cannot run Reims vGPU."
  exit 72
fi

if [ ! -s "$REIMS_ROM" ]; then
  error "Reims vGPU option ROM is missing at '$REIMS_ROM'."
  exit 72
fi

# Reims vGPU maps the guest's RAM to the host's GPU, so the RAM must be a shared
# memfd. config.sh is sourced later and turns this into the memory backend.
RAM_BACKEND="memfd"

# Without a level of its own, the library writes its warnings into QEMU's log.
: "${REIMS_VGPU_LOG:="warn"}"
export REIMS_VGPU_LOG

QEMU_BIN="$REIMS_DIR/qemu/bin/qemu-system-x86_64"

# Its QEMU is built without Linux native AIO, so its disks use QEMU's thread pool
# unless DISK_IO says otherwise. disk.sh is sourced after this file.
: "${DISK_IO:="threads"}"

# The device and the machine settings it needs follow Reims vGPU's documentation:
# docs/qemu.md, "The reims-graphics device", in https://github.com/steelbrain/reims-vgpu
REIMS_OPTS="-vga none -machine max-ram-below-4g=1G"
REIMS_OPTS+=" -device reims-graphics-pci,id=gfx,bus=pcie.0,addr=0x4,romfile=${REIMS_ROM},displays=4,connected=1"

if [[ "${WIDTH}x${HEIGHT}" != "1920x1080" ]]; then
  REIMS_OPTS+=",resolution=${WIDTH}x${HEIGHT}"
fi

# The screen is served over VNC or the web page. Under VNC, as under "-display none",
# the device would also try to open a window of its own on the host's desktop.
: "${REIMS_VGPU_WINDOW:="0"}"
export REIMS_VGPU_WINDOW

case "${DISPLAY,,}" in

  "vnc" )
    DISPLAY_OPTS="-display vnc=:${port}${LOSSY_OPT} ${REIMS_OPTS}" ;;
  "web" )
    DISPLAY_OPTS="-display vnc=:${port},websocket=unix:${WSS_SOCKET}${LOSSY_OPT} ${REIMS_OPTS}" ;;
  "disabled" | "none" )
    DISPLAY_OPTS="-display none ${REIMS_OPTS}" ;;
  * )
    DISPLAY_OPTS="-display ${DISPLAY} ${REIMS_OPTS}" ;;

esac

echo
info "Hardware rendering enabled successfully. Beware that this feature is still experimental!"

return 0
