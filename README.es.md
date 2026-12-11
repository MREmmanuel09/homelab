# Homelab

Documentación saneada de mi homelab: guía de despliegue y seguridad, un
incidente de red real con su postmortem, y los flujos de CI/CD, backups y
publicación detrás.

**Demo pública:** https://darkhomelab.tail01138b.ts.net

## Contenido

- [HOMELAB.es.md](docs/HOMELAB.es.md) · [English](docs/HOMELAB.md) — guía de
  despliegue y seguridad (SSH, firewall, Tailscale, Docker, backups).
- [NETWORK-INCIDENT.es.md](docs/NETWORK-INCIDENT.es.md) · [English](docs/NETWORK-INCIDENT.md)
  — postmortem: mismo SSID en dos routers → roaming silencioso → server aislado.
- [CI-CD.es.md](docs/CI-CD.es.md) · [English](docs/CI-CD.md) — CI, deploys con
  aprobación, backup/restore y el pipeline de snapshot público saneado.
- [OPERATIONS.es.md](docs/OPERATIONS.es.md) · [English](docs/OPERATIONS.md) —
  endurecimiento, backups, rotación de secretos, monitoreo y checklist de
  mantenimiento.

## Convenciones

- Las IPs de ejemplo usan rangos de documentación (`192.0.2.0/24`, `198.51.100.0/24`).
- Los secretos nunca viven en este repo: sólo variables de entorno.
- [`scripts/check-sanitization.sh`](scripts/check-sanitization.sh) es el gate:
  falla si aparece una IP privada, MAC real, hostname `*.ts.net` no permitido,
  email personal o un secreto.

## Aviso

Es documentación de referencia, no una configuración lista para copiar tal
cual: adaptá puertos, rutas y usuarios a tu entorno.
