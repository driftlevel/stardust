#!/bin/sh
# Post-install for the stardust-relay package (deb and rpm).
# Load the AppArmor profile now rather than at next boot, and make systemd see
# the unit. The service is NOT enabled or started automatically: a DHCP
# relay answering on the wrong network is disruptive, so the admin opts in with
#   systemctl enable --now stardust-relay
set -e

PROFILE=/etc/apparmor.d/usr.local.bin.stardust-relay
if [ -f "$PROFILE" ] && command -v apparmor_parser >/dev/null 2>&1 \
   && [ -d /sys/kernel/security/apparmor ]; then
    apparmor_parser -r "$PROFILE" || echo "warning: failed to load AppArmor profile $PROFILE" >&2
fi

if [ -d /run/systemd/system ]; then
    systemctl daemon-reload || true
fi

exit 0
