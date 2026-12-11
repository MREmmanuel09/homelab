> Español: [OPERATIONS.es.md](./OPERATIONS.es.md)

# Operations: hardening and maintenance

Day-2 practices for this homelab: how access is restricted, how the stack stays
small, and how data is backed up, restored and rotated. Commands are for Ubuntu
and assume the app lives in `~/app` with the compose file
`docker-compose.prod.yml`.

## 1. Access model

**Decision:** SSH key-only auth is *not* enforced here. Password auth is kept for
convenience, so the real perimeter is the private LAN + tailnet, `ufw limit` on
port 22 and `fail2ban`. If you can use keys, prefer
`PasswordAuthentication no`.

Reachable from the outside: only the HTTPS funnel to Caddy (`:80`). SSH is never
published on the internet.

### SSH

```bash
sudo tee /etc/ssh/sshd_config.d/99-hardening.conf >/dev/null <<'EOF'
PermitRootLogin no
MaxAuthTries 3
LoginGraceTime 20
AllowUsers <user>
# PasswordAuthentication no   # enable after testing key auth from every device
EOF
sudo sshd -t && sudo systemctl reload ssh
sudo sshd -T | grep -Ei 'passwordauth|permitroot|allowusers|maxauthtries'
```

Always test from a second terminal before closing the current session.

### Firewall (UFW)

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw limit from 192.0.2.0/24 to any port 22 proto tcp   # ← your LAN
sudo ufw allow in on tailscale0 to any port 22 proto tcp    # SSH over the tailnet
sudo ufw --force enable
sudo ufw status verbose
```

Caddy listens on `:80`, but the funnel reaches it through localhost, so no rule
is needed for it.

### Brute-force protection

```bash
sudo apt install -y fail2ban
sudo tee /etc/fail2ban/jail.d/sshd.local >/dev/null <<'EOF'
[sshd]
enabled = true
maxretry = 5
bantime = 1h
findtime = 10m
EOF
sudo systemctl enable --now fail2ban
sudo fail2ban-client status sshd
```

### Tailscale

```bash
tailscale status
tailscale funnel status   # expected: only https:443 -> http://localhost:80
```

In the admin console: disable key expiry for the server, keep the ACL at least
privilege (your devices → `tcp:22`; CI tag → `tcp:22`), and rotate auth keys.

## 2. Exposure checklist (run after any change)

```bash
sudo ss -tlnp
sudo ufw status verbose
tailscale funnel status
docker compose -f docker-compose.prod.yml ps
```

Expected: only Caddy on `:80`, SSH on `:22`, and Mailpit/Postfix bound to
`127.0.0.1` or the internal Docker network. There must be no published ports for
the app (`3000`), PostgreSQL (`5432`) or Mailpit (`8025`/`1025`).

From a network outside your LAN, a port scan of the public hostname should show
only `443`.

## 3. Containers

Current posture (see `docker-compose.prod.yml`):

- app runs as a non-root user (`1001`), `read_only: true`, with `tmpfs` for
  `/tmp` and `.next/cache`, and memory limits.
- database has no published ports; it is only reachable on the Docker network.
- Caddy runs with `cap_drop: ALL` + `NET_BIND_SERVICE` and `no-new-privileges`.
- uploads live in a named volume, never in the image.

Additional hardening:

```bash
# Pin images that use :latest (mailpit/postfix) and note their digests
docker image inspect --format '{{index .RepoDigests 0}}' postgres:16-alpine caddy:2-alpine

# Add to db/mailpit in the compose file:
#   security_opt:
#     - no-new-privileges:true

# Monthly update + vulnerability scan
cd ~/app
docker compose -f docker-compose.prod.yml pull
docker compose -f docker-compose.prod.yml up -d
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock \
  aquasec/trivy image app:latest
```

Never mount `/var/run/docker.sock` into an application container.

## 4. Backups

`scripts/backup.sh` writes one timestamped folder with `db.sql.gz`,
`uploads.tar.gz`, `env.bak` (mode 600), `SHA256SUMS` and rotates by age
(`KEEP_DAYS`, 30 by default).

```bash
# Daily cron (if not present)
crontab -e
# 0 4 * * * APP_DIR=$HOME/app BACKUP_DIR=$HOME/backups/app \
#   bash $HOME/app/scripts/backup.sh >> $HOME/backups/app/backup.log 2>&1

# 3-2-1: copy off the server (another disk or an encrypted remote)
rsync -a --delete ~/backups/app/ /mnt/backup/app/
rclone sync ~/backups/app remote:app-backups --progress

# Restore test (staging first, it is destructive)
bash scripts/restore.sh ~/backups/app/<timestamp>
```

Deploy-time backups (`pre-*`) live on the same disk as production: they are not
an offsite copy.

## 5. Secret rotation

```bash
cd ~/app
cp .env .env.bak-$(date +%F) && chmod 600 .env.bak-*
openssl rand -base64 48    # new SESSION_PASSWORD (invalidates sessions)
openssl rand -hex 16      # new DB_PASSWORD (hex: safe inside DATABASE_URL)
```

After editing `.env`:

```bash
docker compose -f docker-compose.prod.yml exec -T db \
  psql -U app -d app_db -c "ALTER USER app WITH PASSWORD '<new DB password>';"
docker compose -f docker-compose.prod.yml up -d --force-recreate app
```

Rotate as well: SMTP app password, GitHub deploy keys, Tailscale auth keys.
`.env` and its backups must stay `600` and outside the repository.

## 6. Admin account

The seed aborts in production without `SEED_ADMIN_PASSWORD` (no default admin).
Check that the deployed `.env` sets it, without printing the value:

```bash
grep -q '^SEED_ADMIN_PASSWORD=.\+' ~/app/.env && echo configured || echo 'USING DEFAULT - change it'
```

Use a long, unique password and change it from the admin panel.

## 7. Deploying

- Automated: the GitHub Actions *Deploy* workflow needs the repository secrets
  `TS_AUTHKEY`, `HOMELAB_SSH_HOST`, `HOMELAB_SSH_USER`, `HOMELAB_SSH_KEY` and
  `HOMELAB_APP_DIR`.
- Manual fallback: on the server, update the local mirror, then run
  `bash scripts/deploy.sh <sha>` from `~/app`. The script backs up, builds,
  migrates if the schema changed, healthchecks and rolls back on failure.

If the server pulls from a local bare mirror instead of GitHub directly, update
the mirror first (`git fetch origin main:main` inside the mirror) and give it a
read-only deploy key.

## 8. Monitoring and logs

- Uptime Kuma / Healthchecks.io with email alerts.
- Disk-space alert (a full disk breaks PostgreSQL and Docker).
- Docker log rotation per service:

```yaml
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
```

## 9. Periodic checklist

Monthly:

- [ ] `docker compose pull && up -d`; rebuild the app image.
- [ ] `npm audit --omit=dev` and dependency updates.
- [ ] `scripts/check-sanitization.sh` before publishing anything.
- [ ] Verify backups exist offsite and `df -h` is healthy.

Quarterly:

- [ ] Restore test from an offsite backup.
- [ ] Rotate `SESSION_PASSWORD`, DB password, SMTP password and auth keys.
- [ ] Review Tailscale ACLs, deploy keys and GitHub secrets.
- [ ] Review `docker compose ps`, `ufw status` and open ports.
