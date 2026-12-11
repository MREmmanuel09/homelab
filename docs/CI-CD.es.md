> English: [CI-CD.md](./CI-CD.md)

# CI/CD y DevOps en el homelab

Cómo se testea, despliega y respalda una app Next.js + PostgreSQL
conteinerizada en un solo servidor casero, y cómo se publica un snapshot
saneado a un espejo público. Sin servidores en la nube: GitHub Actions se une a
una red privada de Tailscale y llega al homelab por SSH.

## Vista general del pipeline

```
PR / push ──► CI: lint · typecheck · test · build
                    │
                    ▼
              merge a main
                    │
                    ▼
     Workflow de deploy ── aprobación manual (GitHub Environment)
                    │
     runner efímero se une a la tailnet (tag:ci)
                    │
                    ▼
        SSH (sin puertos públicos) ──► deploy.sh <sha>
                                    │
      pin commit ─► backup ─► build ─► migrate? ─► up ─► healthcheck
                                    │                       │
                                    └──── rollback ◄────────┘
```

## 1. CI

`ci.yml` corre en cada push y pull request: `npm ci`, `prisma generate`, lint,
typecheck, tests y un build de producción con variables de entorno dummy (el
schema real de la base vive en el servidor). El workflow de deploy lo reutiliza
vía `workflow_call`: nada se publica si CI no está verde.

## 2. Deploy con aprobación

`deploy.yml` se dispara en `main` (o manualmente) y tiene dos jobs:

1. `ci` — el workflow reutilizable de arriba.
2. `deploy` — corre en el environment `production`, que tiene **reviewers
   requeridos**. Ese clic de aprobación es el botón de deploy.

El runner es efímero: instala Tailscale con una auth key de corta duración, se
une a la tailnet como `tag:ci` y abre SSH al homelab. El servidor **no expone
SSH público**; la ACL de la tailnet sólo permite `tag:ci → tag:homelab` en
`tcp:22`. Al terminar el job, el runner desaparece.

En el server, el clon de trabajo puede hacer pull desde un **espejo bare local**
en vez de GitHub directo. El espejo se actualiza desde el repo canónico con una
deploy key de sólo lectura (`git fetch origin main:main`), así el deploy de
producción no depende de la disponibilidad de GitHub:

```
GitHub (canónico) ──deploy key read-only──► espejo bare ──► clon de trabajo ──► deploy.sh
```

## 3. Anatomía de `deploy.sh`

`scripts/deploy.sh <sha>` está pensado para fallar seguro:

1. **Fija** el commit pedido (el SHA anterior queda en memoria).
2. **Backup** de la base (`pg_dump | gzip`) y del volumen de uploads antes de
   tocar nada.
3. **Build** de la imagen nueva y levanta el stack.
4. **Migra** sólo si cambió `prisma/schema.prisma` o `prisma/migrations` entre
   ambos commits (`prisma migrate deploy`).
5. **Healthcheck** desde dentro del contenedor (12 intentos, 10 s entre cada
   uno) contra un endpoint real.
6. Ante cualquier error, un `trap` ejecuta **rollback**: vuelve al commit
   anterior, rebuild y up, y restaura el dump pre-deploy si hubo migración.

## 4. Backups y restore

`backup.sh` (cron, diario) escribe una carpeta con timestamp que contiene:

- `db.sql.gz` — `pg_dump` de la base
- `uploads.tar.gz` — el volumen de uploads
- `env.bak` — el archivo de entorno (permisos 600)
- `SHA256SUMS` — verificación de integridad
- rotación por antigüedad (`KEEP_DAYS`, 30 por defecto)

Los backups se copian fuera del servidor (rsync/rclone). `restore.sh` verifica
los checksums, detiene la app, restaura base y uploads, y vuelve a levantarla.
Es destructivo por diseño: probalo primero en una copia de staging.

## 5. Snapshot público saneado

Un workflow aparte publica un espejo de portafolio sin filtrar historial
privado:

- `sync-public.sh` copia el árbol tracked a un worktree temporal.
- **Fail-closed:** sin los valores privados de reemplazo (`PRIVATE_VALUES_JSON`
  o `.private-values.json`) se niega a publicar.
- Los valores reales se reemplazan por placeholders y después un **gate**
  escanea todo el snapshot por PII, secretos, IPs privadas y archivos
  prohibidos. Cualquier hallazgo aborta el push.
- El snapshot se commitea como **commit huérfano** (sin padre) y se pushea con
  force a la rama pública. El repo público queda con exactamente un commit por
  sync y nunca ve el historial privado.

## 6. Prácticas de seguridad

- **Mínimo privilegio:** usuario `deploy` dedicado; la llave SSH se restringe
  con `command=`, `no-pty`, `no-port-forwarding` y `no-agent-forwarding`.
- **Sin puertos públicos:** SSH sólo por la tailnet; la única entrada pública
  es el funnel HTTPS hacia Caddy.
- Auth keys de Tailscale de corta duración, rotadas cada 30–90 días.
- Secretos en GitHub Environments, nunca en el repositorio.
- Todo cambio pasa por PR + CI + aprobación manual.
- Backups cifrados en reposo cuando salen de la máquina.

## 7. Notas de diseño

- Los snapshots huérfanos le ganan a reescribir historial en un espejo: no hay
  historial privado que filtrar.
- Un deploy que no puede volver atrás no es un deploy: backup primero,
  migración condicional, healthcheck real.
- El gate es parte del pipeline, no una checklist: si falla, no se publica
  nada.
