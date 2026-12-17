# Runner maintenance scripts

## Host setup (`setup-runner-maintenance.sh`)

Run once on the Gitea runner host (Debian or Ubuntu). It is safe to run again.

```sh
sudo ./setup-runner-maintenance.sh [REBOOT_TIME] [RUNNER_UNIT]
```

- `REBOOT_TIME` is the `HH:MM` time on Saturday when the host reboots if
  updates need it. It defaults to `04:00`.
- `RUNNER_UNIT` is the systemd unit of the runner. It defaults to
  `gitea-runner.service`.

The script:

- installs `unattended-upgrades`, which installs security updates daily but
  never reboots on its own (`/etc/apt/apt.conf.d/52runner-unattended-upgrades`),
- installs `runner-weekly-reboot.timer`, which reboots the host on Saturdays
  at the chosen time, only if `/var/run/reboot-required` exists,
- installs `runner-docker-prune.timer`, which weekly runs
  `docker image prune --all --force --filter until=168h`,
- adds a drop-in so the runner starts after Docker, and warns if the runner
  unit is not enabled.

Docker engine packages come from Docker's own apt repository, which
unattended-upgrades does not update by default. Update them manually.

The prune removes images that no container uses, including the cached job
image. The next job pulls it again.

### Checking it works

```sh
unattended-upgrade --dry-run --debug
systemctl list-timers apt-daily-upgrade.timer runner-docker-prune.timer runner-weekly-reboot.timer
journalctl -u runner-docker-prune.service
less /var/log/unattended-upgrades/unattended-upgrades.log
```

### Updating the runner manually

The service is `gitea-runner`. It runs `/usr/local/bin/gitea-runner` with the
config at `/etc/gitea-runner/config.yaml`. The binary comes from the
[act_runner releases](https://gitea.com/gitea/act_runner/releases).

Wait until no job is running (check the runner in Gitea under
**Site Administration → Actions → Runners**), then:

```sh
sudo systemctl stop gitea-runner
sudo cp /usr/local/bin/gitea-runner /usr/local/bin/gitea-runner.bak
# Download the new binary from the releases page, then install it under the name the service expects
sudo install -m 755 ./act_runner-<version>-linux-amd64 /usr/local/bin/gitea-runner
sudo systemctl start gitea-runner
gitea-runner --version
```

The config and registration stay in `/etc/gitea-runner`, so the runner does not
need to register again. Confirm the runner shows as idle in Gitea afterwards.
To roll back, stop the service, copy `gitea-runner.bak` back over
`/usr/local/bin/gitea-runner`, and start the service.
