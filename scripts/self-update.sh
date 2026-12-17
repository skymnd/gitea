#!/usr/bin/env bash

# Pulls the latest commit of this repo and redeploys the Gitea stack when
# something changed. Meant to run from a systemd timer on the
# Gitea host (see setup-self-update.sh), so a Gitea restart can never
# interrupt the job that triggered it.
#
# Steps: lock, fetch, dump the database, fast-forward, pull images, start,
# health check, roll back to the previous revision on failure.
#
# Image pruning is left to the shared Ansible deploy that already runs on
# this VM.

set -euo pipefail

BRANCH="${BRANCH:-main}"
KEEP_BACKUPS="${KEEP_BACKUPS:-5}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-180}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BACKUP_DIR="$REPO_DIR/backups"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"
}

wait_for_healthy() {
    local waited=0
    while ((waited < HEALTH_TIMEOUT)); do
        if docker compose exec -T server curl -fsS -o /dev/null http://localhost:3000/api/healthz 2>/dev/null; then
            return 0
        fi
        sleep 5
        waited=$((waited + 5))
    done
    return 1
}

dump_database() {
    install -d -m 700 "$BACKUP_DIR"
    local target
    target="$BACKUP_DIR/gitea-$(date '+%Y%m%d-%H%M%S').sql.gz"

    if ! docker compose ps --status running --services | grep -qx db; then
        log "Database container is not running, skipping dump."
        return 0
    fi

    # Write to a temporary file so a failed dump never looks like a backup.
    # shellcheck disable=SC2016  # variables expand inside the container
    docker compose exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' \
        | gzip > "$target.partial"
    mv "$target.partial" "$target"
    log "Database dump written to $target"

    # Keep only the newest KEEP_BACKUPS dumps
    # shellcheck disable=SC2012
    ls -1t "$BACKUP_DIR"/gitea-*.sql.gz 2>/dev/null \
        | tail -n +"$((KEEP_BACKUPS + 1))" \
        | xargs -r rm -f --
}

deploy() {
    docker compose pull
    docker compose up -d --remove-orphans
}

main() {
    cd "$REPO_DIR"

    # Only one update at a time
    exec 9> "$REPO_DIR/.self-update.lock"
    if ! flock -n 9; then
        log "Another update is already running."
        return 0
    fi

    if ! git diff --quiet || ! git diff --cached --quiet; then
        log "Refusing to update: the checkout has uncommitted changes."
        return 1
    fi

    git fetch --quiet origin "$BRANCH"

    local previous target
    previous="$(git rev-parse HEAD)"
    target="$(git rev-parse "origin/$BRANCH")"

    if [[ "$previous" == "$target" ]]; then
        log "Already up to date at ${previous:0:12}."
        return 0
    fi

    log "Updating ${previous:0:12} -> ${target:0:12}"

    dump_database

    git merge --ff-only --quiet "origin/$BRANCH"

    if deploy && wait_for_healthy; then
        log "Gitea is healthy on ${target:0:12}."
        return 0
    fi

    log "Deployment failed or Gitea did not become healthy. Rolling back to ${previous:0:12}."
    git reset --hard --quiet "$previous"
    deploy || true

    if wait_for_healthy; then
        log "Rolled back. Gitea is healthy on ${previous:0:12}."
    else
        log "Gitea is still unhealthy after rollback."
    fi
    log "If the new version migrated the database, restore the latest dump from $BACKUP_DIR."
    return 1
}

# Run in a function and exit explicitly so that editing this file during
# the git fast-forward cannot change what bash executes next.
main "$@"
exit $?
