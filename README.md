# Gitea in a homelab

This repo is my personal configuration for using gitea
on my homelab.
Gitea is an all-in-one software development service.
The
[Gitea docs](https://docs.gitea.com/)
are pretty good and can explain a bit more about what that
means.

## Environment Variables

I've added some extra environment variables to:
1. Enable Prometheus metrics
2. Configure Gitea for use behind a reverse proxy
3. Keep email addresses private

I set up SSO via authentik through the UI by following
the [docs](https://integrations.goauthentik.io/development/gitea/).

## Backup

I've selected some repos to be pushed to GitHub
every so often as a backup. See the docs on
[Repository Mirrors](https://docs.gitea.com/usage/repo-mirror#setting-up-a-push-mirror-from-gitea-to-github).

## Access

Gitea is accessed through Traefik.
To access Gitea without using Traefik, port `3000:3000` will need
to be exposed in the `docker-compose.yml` file.

## Automatic updates

Renovate merges new image versions into this repo, but the Gitea host has to
pull and apply them. This is done on the host itself with a systemd timer, not
by the Gitea runner, so a Gitea restart can never interrupt the job that
triggered it.

Set it up once on the Gitea host, from the checkout (needs `docker-compose.yml`
and a working `.env`, and a user in the `docker` group):

```sh
sudo ./scripts/setup-self-update.sh [RUN_USER] [TIME]
```

`RUN_USER` defaults to `md` and `TIME` to `03:00`. The timer runs on Saturdays.

Each run (`scripts/self-update.sh`):

1. fetches `origin/main` and exits if nothing changed,
2. dumps the Postgres database to `backups/` (the newest 5 are kept),
3. fast-forwards the checkout, pulls images and runs `docker compose up -d`,
4. waits for `/api/healthz` to succeed,
5. on failure, resets the checkout to the previous commit and redeploys it.

The host's shared Ansible deploy already patches the OS and prunes images, so
the script does neither.

If an upgrade fails after Gitea has migrated the database, an older image may
not start against the migrated schema. Restore the latest dump:

```sh
gunzip -c backups/<dump>.sql.gz | docker compose exec -T db sh -c 'psql -U "$POSTGRES_USER" "$POSTGRES_DB"'
```

Restore into an empty database (stop `server`, drop and recreate the database
first).

Check or trigger it:

```sh
systemctl list-timers gitea-self-update.timer
sudo systemctl start gitea-self-update.service
journalctl -u gitea-self-update.service -n 50
```
