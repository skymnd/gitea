#!/usr/bin/env bash

# This script is intended to be run once on the Gitea runner host.
# It configures:
#   - unattended-upgrades, with reboots only on Saturdays (when one is needed)
#   - a weekly systemd timer that prunes unused Docker images
#   - a drop-in so the runner starts after Docker
#
# It is idempotent and safe to run again.
#
# Usage: sudo ./setup-runner-maintenance.sh [REBOOT_TIME] [RUNNER_UNIT]
#   REBOOT_TIME  HH:MM on Saturday, default 04:00
#   RUNNER_UNIT  systemd unit name, default gitea-runner.service

set -euo pipefail

REBOOT_TIME="${1:-04:00}"
RUNNER_UNIT="${2:-gitea-runner.service}"
PRUNE_MAX_AGE="168h"

if [[ $EUID -ne 0 ]]; then
    echo "Please run this script as root or using sudo."
    exit 1
fi

if [[ ! "$REBOOT_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
    echo "Invalid reboot time '$REBOOT_TIME'. Use HH:MM (24 hour)."
    exit 1
fi

if [[ ! "$RUNNER_UNIT" =~ ^[A-Za-z0-9_.@-]+\.service$ ]]; then
    echo "Invalid runner unit '$RUNNER_UNIT'. Expected a name ending in .service."
    exit 1
fi

if ! command -v apt-get >/dev/null; then
    echo "This script supports Debian and Ubuntu hosts only."
    exit 1
fi

echo "Configuring unattended-upgrades..."

DEBIAN_FRONTEND=noninteractive apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq unattended-upgrades

# Enable the periodic apt timers
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF

# Sorts after 50unattended-upgrades so these values win
cat > /etc/apt/apt.conf.d/52runner-unattended-upgrades <<EOF
// Managed by setup-runner-maintenance.sh
Unattended-Upgrade::Remove-Unused-Dependencies "true";
// unattended-upgrades can only reboot daily, so rebooting is handled by
// runner-weekly-reboot.timer instead (Saturdays only).
Unattended-Upgrade::Automatic-Reboot "false";
EOF

echo "Configuring Saturday reboot at $REBOOT_TIME..."

cat > /etc/systemd/system/runner-weekly-reboot.service <<'EOF'
[Unit]
Description=Reboot the runner host if updates require it

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'if [ -f /var/run/reboot-required ]; then /usr/bin/systemctl reboot; fi'
EOF

cat > /etc/systemd/system/runner-weekly-reboot.timer <<EOF
[Unit]
Description=Saturday reboot of the runner host when required

[Timer]
OnCalendar=Sat *-*-* $REBOOT_TIME:00

[Install]
WantedBy=timers.target
EOF

echo "Configuring weekly Docker image prune..."

cat > /etc/systemd/system/runner-docker-prune.service <<EOF
[Unit]
Description=Remove unused Docker images from the runner host
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
ExecStart=/usr/bin/docker image prune --all --force --filter until=$PRUNE_MAX_AGE
EOF

cat > /etc/systemd/system/runner-docker-prune.timer <<'EOF'
[Unit]
Description=Weekly Docker image prune on the runner host

[Timer]
OnCalendar=weekly
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
EOF

echo "Configuring $RUNNER_UNIT to start after Docker..."

DROPIN_DIR="/etc/systemd/system/${RUNNER_UNIT}.d"
install -d -m 755 "$DROPIN_DIR"

cat > "$DROPIN_DIR/after-docker.conf" <<'EOF'
[Unit]
After=docker.service
Wants=docker.service
EOF

systemctl daemon-reload
systemctl enable --now apt-daily.timer apt-daily-upgrade.timer
systemctl enable --now runner-docker-prune.timer runner-weekly-reboot.timer

if systemctl cat "$RUNNER_UNIT" >/dev/null 2>&1; then
    if [[ "$(systemctl is-enabled "$RUNNER_UNIT" 2>/dev/null || true)" != "enabled" ]]; then
        echo "WARNING: $RUNNER_UNIT is not enabled and will not start after a reboot."
        echo "         Run: systemctl enable $RUNNER_UNIT"
    fi
else
    echo "WARNING: unit $RUNNER_UNIT not found."
    echo "         Pass the correct unit name as the second argument."
fi

echo
echo "Runner maintenance configured successfully!"
echo
echo "Reboot (only if required): Saturdays at $REBOOT_TIME"
echo "Image prune: weekly, images unused and older than $PRUNE_MAX_AGE"
echo
echo "Verify with:"
echo "  unattended-upgrade --dry-run --debug"
echo "  systemctl list-timers apt-daily-upgrade.timer runner-docker-prune.timer runner-weekly-reboot.timer"
