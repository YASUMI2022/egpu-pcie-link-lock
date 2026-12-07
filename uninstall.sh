#!/bin/sh
# Remove egpu-link-lock. Register changes stay until the next reboot or GPU reset.
# SPDX-License-Identifier: MIT
set -eu
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
systemctl disable --now egpu-link-lock.service 2>/dev/null || true
rm -f /etc/systemd/system/egpu-link-lock.service /etc/udev/rules.d/99-egpu-link-lock.rules \
	/usr/local/sbin/egpu-link-lock.sh /usr/local/sbin/egpu-diagnose.sh
systemctl daemon-reload
udevadm control --reload
echo "removed; reboot to restore the default link settings (log kept at /var/log/egpu-link-lock.log)"
