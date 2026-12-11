> Español: [CI-CD.es.md](./CI-CD.es.md)

# CI/CD and DevOps on the homelab

How a containerized Next.js + PostgreSQL app is tested, deployed and backed up
on a single home server, and how a sanitized snapshot is published to a public
mirror. No cloud servers: GitHub Actions joins a private Tailscale network and
reaches the homelab over SSH.

## Pipeline overview

```
PR / push ──► CI: lint · typecheck · test · build
                    │
                    ▼
              merge to main
                    │
                    ▼
     Deploy workflow ── manual approval (GitHub Environment)
                    │
     ephemeral runner joins the tailnet (tag:ci)
                    │
                    ▼
        SSH (no public ports) ──► deploy.sh <sha>
                                    │
      pin commit ─► backup ─► build ─► migrate? ─► up ─► healthcheck
                                    │                       │
                                    └──── rollback ◄────────┘
```

## 1. CI

`ci.yml` runs on every push and pull request: `npm ci`, `prisma generate`,
lint, typecheck, tests and a production build with dummy environment values
(the real database schema lives on the server). The deploy workflow reuses it
through `workflow_call`, so nothing ships unless CI is green.

## 2. Gated deploy

`deploy.yml` triggers on `main` (or manually) and has two jobs:

1. `ci` — the reusable workflow above.
2. `deploy` — runs in the `production` environment, which has **required
   reviewers**. That one-click approval is the deploy button.

The runner is ephemeral: it installs Tailscale with a short-lived auth key,
joins the tailnet as `tag:ci`, and opens SSH to the homelab. The server has
**no public SSH port**; the tailnet ACL only allows `tag:ci → tag:homelab` on
`tcp:22`. When the job ends the runner disappears.

On the server, the working clone can pull from a **local bare mirror** instead
of GitHub directly. The mirror is updated from the canonical repo with a
read-only deploy key (`git fetch origin main:main`), so production deploys do
not depend on GitHub availability:

```
GitHub (canonical) ──read-only deploy key──► bare mirror ──► working clone ──► deploy.sh
```

## 3. `deploy.sh` anatomy

`scripts/deploy.sh <sha>` is fail-safe by design:

1. **Pin** the requested commit (the previous SHA is kept in memory).
2. **Backup** the database (`pg_dump | gzip`) and the uploads volume before
   touching anything.
3. **Build** the new image and bring the stack up.
4. **Migrate** only if `prisma/schema.prisma` or `prisma/migrations` changed
   between both commits (`prisma migrate deploy`).
5. **Healthcheck** the app from inside the container (12 attempts, 10 s
   apart) against a real endpoint.
6. On any error a `trap` runs **rollback**: checkout the previous commit,
   rebuild and up, and restore the pre-deploy database dump if a migration
   had run.

## 4. Backups and restore

`backup.sh` (cron, daily) writes one timestamped folder with:

- `db.sql.gz` — `pg_dump` of the database
- `uploads.tar.gz` — the uploads volume
- `env.bak` — the environment file (mode 600)
- `SHA256SUMS` — integrity check
- rotation by age (`KEEP_DAYS`, 30 by default)

Backups are copied off the server (rsync/rclone). `restore.sh` verifies the
checksums, stops the app, restores database and uploads, and starts the app
again. It is destructive by design: test it on a staging copy first.

## 5. Sanitized public snapshot

A separate workflow publishes a portfolio mirror without leaking private
history:

- `sync-public.sh` copies the tracked tree into a temporary worktree.
- **Fail-closed:** without private replacement values (`PRIVATE_VALUES_JSON`
  or `.private-values.json`) it refuses to publish.
- Real values are replaced by placeholders, then a **gate** scans the whole
  snapshot for PII, secrets, private IPs and forbidden files. Any hit aborts
  the push.
- The snapshot is committed as an **orphan commit** (no parent) and force
  pushed to the public branch. The public repo keeps exactly one commit per
  sync and never sees the private history.

## 6. Security practices

- **Least privilege:** dedicated `deploy` user; the SSH key is restricted with
  `command=`, `no-pty`, `no-port-forwarding` and `no-agent-forwarding`.
- **No public ports:** SSH only over the tailnet; the only public entry is the
  HTTPS funnel to Caddy.
- Short-lived Tailscale auth keys, rotated every 30–90 days.
- Secrets in GitHub Environments, never in the repository.
- Every change goes through PR + CI + manual approval.
- Backups encrypted at rest when they leave the machine.

## 7. Design notes

- Orphan snapshots beat history rewriting for a mirror: there is no private
  history to leak.
- A deploy that cannot roll back is not a deploy: back up first, migrate
  conditionally, healthcheck for real.
- The gate is part of the pipeline, not a checklist: if it fails, nothing is
  published.
