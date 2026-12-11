# Homelab

Sanitized documentation of my homelab: deployment and security guide, a real
network incident with its postmortem, and the CI/CD, backup and publishing
workflows behind it.

**Public demo:** https://darkhomelab.tail01138b.ts.net

## Contents

- [HOMELAB.md](docs/HOMELAB.md) · [español](docs/HOMELAB.es.md) — deployment and
  security guide (SSH, firewall, Tailscale, Docker, backups).
- [NETWORK-INCIDENT.md](docs/NETWORK-INCIDENT.md) · [español](docs/NETWORK-INCIDENT.es.md)
  — postmortem: same SSID on two routers → silent roaming → isolated server.
- [CI-CD.md](docs/CI-CD.md) · [español](docs/CI-CD.es.md) — CI, gated deploys,
  backup/restore and the sanitized public-snapshot pipeline.
- [OPERATIONS.md](docs/OPERATIONS.md) · [español](docs/OPERATIONS.es.md) —
  hardening, backups, secret rotation, monitoring and the maintenance checklist.

## Conventions

- Example IPs use documentation ranges (`192.0.2.0/24`, `198.51.100.0/24`).
- Secrets never live in this repo: environment variables only.
- [`scripts/check-sanitization.sh`](scripts/check-sanitization.sh) is the gate:
  it fails on private IPs, real MACs, non-allowed `*.ts.net` hostnames,
  personal emails or secrets.

## Notice

Reference documentation, not a copy-paste production config: adapt ports,
paths and users to your own environment.
