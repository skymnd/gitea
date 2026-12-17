#!/usr/bin/env bash

# Installs a systemd timer on the Gitea host that runs self-update.sh.
# Run it once with sudo. It is safe to run again.
#
# Usage: sudo ./setup-self-update.sh [RUN_USER] [TIME]
#   RUN_USER  user that owns the checkout and can run docker, default md
#   TIME      HH:MM on Saturday, default 03:00

set -euo pipefail

RUN_USER="${1:-md}"
RUN_TIME="${2:-03:00}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ $EUID -ne 0 ]]; then
    echo "Please run this script as root or using sudo."
    exit 1
fi

if ! id "$RUN_USER" >/dev/null 2>&1; then
    echo "User does not exist: $RUN_USER"
    exit 1
fi

if [[ ! "$RUN_TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
    echo "Invalid time '$RUN_TIME'. Use HH:MM (24 hour)."
    exit 1
fi

if [[ ! -f "$REPO_DIR/docker-compose.yml" || ! -f "$REPO_DIR/.env" ]]; then
    echo "Expected docker-compose.yml and .env in $REPO_DIR."
    exit 1
fi

if ! id -nG "$RUN_USER" | tr ' ' '\n' | grep -qx docker; then
    echo "User $RUN_USER is not in the docker group."
    exit 1
fi

chmod +x "$REPO_DIR/scripts/self-update.sh"

cat > /etc/systemd/system/gitea-self-update.service <<EOF
[Unit]
Description=Pull the Gitea repo and redeploy the stack if it changed
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
User=$RUN_USER
WorkingDirectory=$REPO_DIR
ExecStart=$REPO_DIR/scripts/self-update.sh
EOF

cat > /etc/systemd/system/gitea-self-update.timer <<EOF
[Unit]
Description=Weekly Gitea self-update

[Timer]
OnCalendar=Sat *-*-* $RUN_TIME:00
Persistent=true

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now gitea-self-update.timer

echo
echo "Gitea self-update configured."
echo "Checkout: $REPO_DIR"
echo "Runs as:  $RUN_USER"
echo "Schedule: Saturdays at $RUN_TIME"
echo
echo "Test it with:"
echo "  sudo systemctl start gitea-self-update.service"
echo "  journalctl -u gitea-self-update.service -n 50"
echo "  systemctl list-timers gitea-self-update.timer"
