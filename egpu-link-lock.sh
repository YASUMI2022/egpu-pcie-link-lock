#!/bin/sh
# egpu-link-lock: stop a Thunderbolt/USB4-attached NVIDIA GPU from changing its
# PCIe link speed on its own.
#
# Why: on some eGPU enclosures the GPU starts a PCIe link retrain when it leaves
# idle (memory clock up-switch). During that retrain, requests to the host time
# out, the GPU System Processor (GSP) is lost (Xid 175 / 154) and, in the worst
# case, the whole host freezes. Setting "Hardware Autonomous Speed Disable" on
# the GPU and on its upstream port stops the GPU from retraining by itself.
#
# What it does, for every matching GPU:
#   1. LnkCtl2 on the GPU and its upstream port: set Target Link Speed
#      (default 2.5 GT/s, see EGPU_TARGET_SPEED) and Hardware Autonomous Speed
#      Disable. Only those bits are written (masked write).
#   2. Runtime power management "on" for the GPU functions and every bridge up
#      to the root complex.
#   3. nvidia-smi persistence mode on.
#
# SPDX-License-Identifier: MIT

set -u

VERSION=0.1.0
WAIT=120
DRY_RUN=0
TARGET=${EGPU_TARGET_SPEED:-1}        # 1=2.5 2=5 3=8 4=16 5=32 GT/s
GPU_OVERRIDE=${EGPU_BDF:-}            # e.g. 0000:3d:00.0, for OCuLink or other non-removable links
NO_PERSIST=${EGPU_NO_PERSISTENCE:-0}
LOG=${EGPU_LOG:-/var/log/egpu-link-lock.log}

usage() {
	cat <<EOF
egpu-link-lock $VERSION

Usage: egpu-link-lock.sh [--wait SECONDS] [--dry-run] [--version] [--help]

  --wait SECONDS  wait up to SECONDS for the nvidia driver to bind the GPU (default 120)
  --dry-run, -n   print what would be written, change nothing

Environment:
  EGPU_BDF=0000:3d:00.0     lock this GPU only (skips auto-detection)
  EGPU_TARGET_SPEED=1..5    target link speed written to LnkCtl2 (default 1 = 2.5 GT/s, the tested value)
  EGPU_NO_PERSISTENCE=1     do not enable nvidia-smi persistence mode
  EGPU_LOG=/path            log file (default /var/log/egpu-link-lock.log)
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
	--wait) WAIT=${2:?--wait needs a value}; shift 2 ;;
	--dry-run | -n) DRY_RUN=1; shift ;;
	--version) echo "$VERSION"; exit 0 ;;
	-h | --help) usage; exit 0 ;;
	[0-9]*) WAIT=$1; shift ;; # bare number, kept for older unit files
	*) usage >&2; exit 2 ;;
	esac
done

case "$TARGET" in 1 | 2 | 3 | 4 | 5) ;; *) echo "EGPU_TARGET_SPEED must be 1..5" >&2; exit 2 ;; esac

log() {
	msg="$(date '+%F %T') $*"
	echo "$msg"
	[ "$DRY_RUN" = 1 ] && return 0
	echo "$msg" >>"$LOG" 2>/dev/null || true
	echo "egpu-link-lock: $*" >/dev/kmsg 2>/dev/null || true
}

if ! command -v setpci >/dev/null 2>&1; then
	log "setpci not found, install pciutils"
	exit 1
fi
if [ "$DRY_RUN" = 0 ] && [ "$(id -u)" != 0 ]; then
	echo "run as root (or use --dry-run)" >&2
	exit 1
fi

speed_name() {
	case "$1" in 1) echo 2.5GT/s ;; 2) echo 5GT/s ;; 3) echo 8GT/s ;; 4) echo 16GT/s ;; 5) echo 32GT/s ;; *) echo "?($1)" ;; esac
}

# A GPU qualifies when it is an NVIDIA display/3D controller bound to the
# nvidia driver and the kernel marks it "removable" (below an external-facing
# Thunderbolt/USB4 port).
is_candidate() {
	d=/sys/bus/pci/devices/$1
	[ "$(cat "$d/vendor" 2>/dev/null)" = 0x10de ] || return 1
	case "$(cat "$d/class" 2>/dev/null)" in 0x0300* | 0x0302*) ;; *) return 1 ;; esac
	[ -e "/sys/bus/pci/drivers/nvidia/$1" ] || return 1
	[ -n "$GPU_OVERRIDE" ] && return 0
	[ "$(cat "$d/removable" 2>/dev/null)" = removable ]
}

find_gpus() {
	if [ -n "$GPU_OVERRIDE" ]; then
		is_candidate "$GPU_OVERRIDE" && echo "$GPU_OVERRIDE"
		return 0
	fi
	for d in /sys/bus/pci/drivers/nvidia/0000:*; do
		[ -e "$d" ] || continue
		b=$(basename "$d")
		is_candidate "$b" && echo "$b"
	done
}

gpus=""
i=0
while [ "$i" -lt "$WAIT" ]; do
	gpus=$(find_gpus)
	[ -n "$gpus" ] && break
	sleep 1
	i=$((i + 1))
done
if [ -z "$gpus" ]; then
	log "no external NVIDIA GPU bound to nvidia within ${WAIT}s, nothing done"
	exit 0
fi

value=$(printf '0x%04x' $((0x20 | TARGET)))
status=0

for gpu in $gpus; do
	port=$(basename "$(dirname "$(readlink -f "/sys/bus/pci/devices/$gpu")")")
	case "$(cat "/sys/bus/pci/devices/$port/class" 2>/dev/null)" in
	0x0604*) ;;
	*) log "$gpu: upstream $port is not a PCI bridge, skipped"; status=1; continue ;;
	esac

	# 1. link control 2 on the upstream port first, then on the GPU
	for dev in $port $gpu; do
		before=$(setpci -s "$dev" CAP_EXP+0x30.W 2>/dev/null) || {
			log "$dev: no PCI Express capability, skipped"
			status=1
			continue
		}
		if [ "$DRY_RUN" = 1 ]; then
			log "[dry-run] $dev LnkCtl2 $before -> would write $value (mask 0x002f: target $(speed_name "$TARGET"), autonomous speed change disabled)"
		else
			setpci -s "$dev" CAP_EXP+0x30.W="$value":0x002f
			log "$dev LnkCtl2 $before -> $(setpci -s "$dev" CAP_EXP+0x30.W)"
		fi
	done

	# 2. runtime PM on: upstream port, all GPU functions, every bridge to the root complex
	slot=${gpu%.*}
	pm_list="$port"
	for f in /sys/bus/pci/devices/"$slot".*; do
		[ -e "$f" ] && pm_list="$pm_list $(basename "$f")"
	done
	for dev in $pm_list; do
		c=/sys/bus/pci/devices/$dev/power/control
		[ -w "$c" ] || continue
		if [ "$DRY_RUN" = 1 ]; then
			log "[dry-run] $dev runtime PM $(cat "$c") -> on"
		else
			echo on >"$c"
		fi
	done
	p=$(readlink -f "/sys/bus/pci/devices/$port")
	while [ -n "$p" ] && case "$(basename "$p")" in pci*) false ;; *) true ;; esac; do
		if [ -w "$p/power/control" ]; then
			if [ "$DRY_RUN" = 1 ]; then
				log "[dry-run] $(basename "$p") runtime PM $(cat "$p/power/control") -> on"
			else
				echo on >"$p/power/control"
			fi
		fi
		p=$(dirname "$p")
	done

	# 3. persistence mode
	if [ "$NO_PERSIST" != 1 ] && command -v nvidia-smi >/dev/null 2>&1; then
		if [ "$DRY_RUN" = 1 ]; then
			log "[dry-run] $gpu nvidia-smi -pm 1"
		elif nvidia-smi -i "$gpu" -pm 1 >/dev/null 2>&1; then
			log "$gpu persistence mode on"
		else
			log "$gpu persistence mode could not be enabled"
		fi
	fi

	# report the current link and warn when it is below what both ends support
	sta=$(setpci -s "$gpu" CAP_EXP+0x12.W 2>/dev/null || echo 0)
	cap_gpu=$(setpci -s "$gpu" CAP_EXP+0x0c.L 2>/dev/null || echo 0)
	cap_port=$(setpci -s "$port" CAP_EXP+0x0c.L 2>/dev/null || echo 0)
	cur=$((0x$sta & 0xf))
	width=$(((0x$sta >> 4) & 0x3f))
	mg=$((0x$cap_gpu & 0xf))
	mp=$((0x$cap_port & 0xf))
	max=$mg
	[ "$mp" -lt "$max" ] && max=$mp
	log "$gpu done: link $(speed_name $cur) x$width (both ends support $(speed_name $max)), LnkCtl2 $(setpci -s "$gpu" CAP_EXP+0x30.W)"
	if [ "$cur" -lt "$max" ]; then
		log "$gpu note: link is below its maximum and will stay there until the next full retrain (for example a reboot with the enclosure attached)"
	fi
done

exit $status
