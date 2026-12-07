#!/bin/sh
# egpu-diagnose: read-only report for an externally attached NVIDIA GPU.
# Prints Markdown you can paste into a test report or bug report.
# It changes nothing. Run as root so lspci can read PCIe capabilities and dmesg.
# It does not print serial numbers, GPU UUIDs, MAC or IP addresses, or hostnames.
#
# SPDX-License-Identifier: MIT

set -u
LC_ALL=C
export LC_ALL

[ "$(id -u)" = 0 ] || echo "> note: not running as root, some fields will be empty" >&2

kv() { printf -- '- %s: %s\n' "$1" "${2:-unknown}"; }
rd() { cat "$1" 2>/dev/null | tr -d '\n'; }

echo "### Host"
kv "Vendor / model" "$(rd /sys/class/dmi/id/sys_vendor) $(rd /sys/class/dmi/id/product_name)"
kv "BIOS" "$(rd /sys/class/dmi/id/bios_vendor) $(rd /sys/class/dmi/id/bios_version) ($(rd /sys/class/dmi/id/bios_date))"
kv "CPU" "$(grep -m1 'model name' /proc/cpuinfo 2>/dev/null | cut -d: -f2- | sed 's/^ //')"
kv "Memory" "$(awk '/MemTotal/{printf "%.0f GiB", $2/1048576}' /proc/meminfo 2>/dev/null)"
# shellcheck disable=SC1091
kv "OS" "$(. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME")"
kv "Kernel" "$(uname -r) ($(uname -m))"
opts=$(tr ' ' '\n' </proc/cmdline 2>/dev/null | grep -E '^(pci|pcie|thunderbolt|nvidia|iommu|intel_iommu|amd_iommu)' | tr '\n' ' ')
kv "Kernel cmdline (pci/thunderbolt/nvidia options)" "${opts:-none}"

echo
echo "### NVIDIA driver"
kv "Kernel module" "$(head -1 /proc/driver/nvidia/version 2>/dev/null | sed 's/  */ /g')"
kv "GSP firmware" "$(grep -h -i 'EnableGpuFirmware' /proc/driver/nvidia/params 2>/dev/null | head -1)"
nvcc=$(command -v nvcc 2>/dev/null || ls /usr/local/cuda/bin/nvcc 2>/dev/null)
kv "CUDA toolkit" "$([ -n "$nvcc" ] && "$nvcc" --version 2>/dev/null | tail -1)"
kv "Container toolkit" "$(nvidia-container-cli --version 2>/dev/null | head -1)"
if command -v nvidia-smi >/dev/null 2>&1; then
	echo
	echo '```'
	nvidia-smi --query-gpu=name,pci.bus_id,vbios_version,memory.total,power.default_limit,pcie.link.gen.current,pcie.link.gen.max,pcie.link.width.current,pcie.link.width.max,persistence_mode --format=csv 2>&1
	echo '```'
fi

echo
echo "### Thunderbolt / USB4"
kv "thunderbolt.clx" "$(rd /sys/module/thunderbolt/parameters/clx)"
found=0
for d in /sys/bus/thunderbolt/devices/*; do
	[ -f "$d/uevent" ] || continue
	case "$(grep -m1 '^DEVTYPE=' "$d/uevent" 2>/dev/null)" in
	DEVTYPE=thunderbolt_device)
		found=1
		[ -n "$(rd "$d/device_name")" ] || continue
		printf -- '- %s: %s %s, NVM %s, generation %s, rx %s x%s, tx %s x%s\n' \
			"$(basename "$d")" "$(rd "$d/vendor_name")" "$(rd "$d/device_name")" "$(rd "$d/nvm_version")" \
			"$(rd "$d/generation")" "$(rd "$d/rx_speed")" "$(rd "$d/rx_lanes")" "$(rd "$d/tx_speed")" "$(rd "$d/tx_lanes")"
		;;
	DEVTYPE=thunderbolt_xdomain)
		echo "- WARNING: $(basename "$d") is another computer (XDomain) on this Thunderbolt chain. Hosts that reconnect there have crashed the thunderbolt driver on the tested machine."
		;;
	esac
done
[ "$found" = 0 ] && echo "- no Thunderbolt devices (OCuLink or another link?)"

echo
echo "### PCIe chain from each NVIDIA GPU to the root port"
for g in /sys/bus/pci/devices/*; do
	[ "$(rd "$g/vendor")" = 0x10de ] || continue
	case "$(rd "$g/class")" in 0x0300* | 0x0302*) ;; *) continue ;; esac
	bdf=$(basename "$g")
	echo
	echo "#### GPU $bdf (removable: $(rd "$g/removable"), driver: $(basename "$(readlink -f "$g/driver" 2>/dev/null)" 2>/dev/null))"
	echo '```'
	p=$(readlink -f "$g")
	while [ -n "$p" ]; do
		b=$(basename "$p")
		case "$b" in pci*) break ;; esac
		lspci -nn -s "$b" 2>/dev/null
		lspci -vv -s "$b" 2>/dev/null | grep -E 'LnkCap:|LnkSta:|LnkCtl2:|CESta:|UESta:|DevSta:' | sed 's/^\s*/    /'
		printf '    runtime PM: %s, setpci LnkCtl2: %s\n' "$(rd "$p/power/control")" "$(setpci -s "$b" CAP_EXP+0x30.W 2>/dev/null)"
		p=$(dirname "$p")
	done
	echo '```'
	for f in /sys/bus/pci/devices/"${bdf%.*}".*; do
		[ "$f" = "$g" ] && continue
		[ -e "$f" ] && echo "- other function $(basename "$f"): $(lspci -nn -s "$(basename "$f")" 2>/dev/null | cut -d' ' -f2-), driver $(basename "$(readlink -f "$f/driver" 2>/dev/null)" 2>/dev/null)"
	done
done

echo
echo "### Errors in this boot"
xid=$(dmesg 2>/dev/null | grep -c 'NVRM: Xid')
kv "NVRM Xid lines" "$xid"
dmesg 2>/dev/null | grep 'NVRM: Xid' | sed -E 's/.*(Xid \([^)]*\): [0-9]+).*/\1/' | sort | uniq -c | sed 's/^/    /'
kv "AER lines" "$(dmesg 2>/dev/null | grep -c -i 'AER:')"
kv "AER owned by OS" "$(dmesg 2>/dev/null | grep -m1 -o '_OSC: OS now controls.*\|_OSC: platform does not support.*' )"
kv "Link retrain / bandwidth messages" "$(dmesg 2>/dev/null | grep -c -i -E 'bandwidth|retrain|link down|link up')"

echo
echo "### egpu-link-lock"
kv "service" "$(systemctl is-enabled egpu-link-lock.service 2>/dev/null) / $(systemctl is-active egpu-link-lock.service 2>/dev/null)"
# read the version string, never execute the installed script
kv "version" "$(sed -n 's/^VERSION=//p' /usr/local/sbin/egpu-link-lock.sh 2>/dev/null | head -1)"
[ -r /var/log/egpu-link-lock.log ] && {
	echo '```'
	grep -a 'done:' /var/log/egpu-link-lock.log | tail -5
	echo '```'
}
