#!/bin/sh
# Install egpu-link-lock. Usage: sudo ./install.sh [--now]
#   --now  also apply the lock immediately (otherwise it takes effect on the next boot)
# SPDX-License-Identifier: MIT
set -eu
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
cd "$(dirname "$0")"
command -v setpci >/dev/null || { echo "setpci not found, install pciutils first" >&2; exit 1; }
command -v systemctl >/dev/null || { echo "systemd is required" >&2; exit 1; }

backup=/var/backups/egpu-link-lock-$(date +%Y%m%d-%H%M%S)
for f in /usr/local/sbin/egpu-link-lock.sh /etc/systemd/system/egpu-link-lock.service /etc/udev/rules.d/99-egpu-link-lock.rules; do
	if [ -e "$f" ]; then mkdir -p "$backup"; cp -a "$f" "$backup/"; fi
done
[ -d "$backup" ] && echo "previous files saved to $backup"

install -D -m 0755 egpu-link-lock.sh /usr/local/sbin/egpu-link-lock.sh
install -D -m 0755 egpu-diagnose.sh /usr/local/sbin/egpu-diagnose.sh
install -D -m 0644 systemd/egpu-link-lock.service /etc/systemd/system/egpu-link-lock.service
install -D -m 0644 udev/99-egpu-link-lock.rules /etc/udev/rules.d/99-egpu-link-lock.rules
systemctl daemon-reload
systemctl enable egpu-link-lock.service
udevadm control --reload

if [ "${1:-}" = "--now" ]; then
	/usr/local/sbin/egpu-link-lock.sh --wait 5
else
	echo "installed; reboot with the enclosure attached, then run: sudo egpu-diagnose.sh"
fi
