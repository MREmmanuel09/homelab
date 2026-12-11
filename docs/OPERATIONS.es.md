> English: [OPERATIONS.md](./OPERATIONS.md)

# Operaciones: endurecimiento y mantenimiento

Prácticas del día a día de este homelab: cómo se restringe el acceso, cómo se
mantiene chico el stack y cómo se respaldan, restauran y rotan los datos. Los
comandos son para Ubuntu y asumen que la app vive en `~/app` con el compose
`docker-compose.prod.yml`.

## 1. Modelo de acceso

**Decisión:** acá *no* se fuerza SSH sólo con llave. Se mantiene autenticación
por contraseña por comodidad, así que el perímetro real es la LAN privada + la
tailnet, `ufw limit` en el puerto 22 y `fail2ban`. Si podés usar llaves,
preferí `PasswordAuthentication no`.

Hacia afuera sólo se expone el funnel HTTPS a Caddy (`:80`). SSH nunca se
publica a internet.

### SSH

```bash
sudo tee /etc/ssh/sshd_config.d/99-hardening.conf >/dev/null <<'EOF'
PermitRootLogin no
MaxAuthTries 3
LoginGraceTime 20
AllowUsers <usuario>
# PasswordAuthentication no   # activar después de probar llave en cada dispositivo
EOF
sudo sshd -t && sudo systemctl reload ssh
sudo sshd -T | grep -Ei 'passwordauth|permitroot|allowusers|maxauthtries'
```

Probá siempre desde otra terminal antes de cerrar la sesión actual.

### Firewall (UFW)

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw limit from 192.0.2.0/24 to any port 22 proto tcp   # ← tu LAN
sudo ufw allow in on tailscale0 to any port 22 proto tcp    # SSH por la tailnet
sudo ufw --force enable
sudo ufw status verbose
```

Caddy escucha en `:80`, pero el funnel llega por localhost, así que no necesita
regla.

### Protección contra fuerza bruta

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
tailscale funnel status   # esperado: sólo https:443 -> http://localhost:80
```

En la consola de administración: deshabilitar la expiración de llave del
server, mantener la ACL con mínimo privilegio (tus dispositivos → `tcp:22`;
tag de CI → `tcp:22`) y rotar las auth keys.

## 2. Checklist de exposición (después de cada cambio)

```bash
sudo ss -tlnp
sudo ufw status verbose
tailscale funnel status
docker compose -f docker-compose.prod.yml ps
```

Esperado: sólo Caddy en `:80`, SSH en `:22` y Mailpit/Postfix en `127.0.0.1` o
en la red interna de Docker. No debe haber puertos publicados para la app
(`3000`), PostgreSQL (`5432`) ni Mailpit (`8025`/`1025`).

Desde una red fuera de tu LAN, un escaneo de puertos del hostname público debe
mostrar sólo `443`.

## 3. Contenedores

Postura actual (ver `docker-compose.prod.yml`):

- la app corre como usuario no-root (`1001`), `read_only: true`, con `tmpfs`
  para `/tmp` y `.next/cache`, y límites de memoria.
- la base no publica puertos: sólo se llega por la red de Docker.
- Caddy corre con `cap_drop: ALL` + `NET_BIND_SERVICE` y `no-new-privileges`.
- los uploads viven en un volumen nombrado, nunca en la imagen.

Endurecimiento adicional:

```bash
# Pinear imágenes que usan :latest (mailpit/postfix) y anotar sus digests
docker image inspect --format '{{index .RepoDigests 0}}' postgres:16-alpine caddy:2-alpine

# Agregar a db/mailpit en el compose:
#   security_opt:
#     - no-new-privileges:true

# Actualización y escaneo mensual
cd ~/app
docker compose -f docker-compose.prod.yml pull
docker compose -f docker-compose.prod.yml up -d
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock \
  aquasec/trivy image app:latest
```

Nunca montes `/var/run/docker.sock` dentro de un contenedor de aplicación.

## 4. Backups

`scripts/backup.sh` escribe una carpeta con timestamp con `db.sql.gz`,
`uploads.tar.gz`, `env.bak` (permisos 600), `SHA256SUMS` y rota por antigüedad
(`KEEP_DAYS`, 30 por defecto).

```bash
# Cron diario (si no existe)
crontab -e
# 0 4 * * * APP_DIR=$HOME/app BACKUP_DIR=$HOME/backups/app \
#   bash $HOME/app/scripts/backup.sh >> $HOME/backups/app/backup.log 2>&1

# 3-2-1: copiar fuera del server (otro disco o remoto cifrado)
rsync -a --delete ~/backups/app/ /mnt/backup/app/
rclone sync ~/backups/app remote:app-backups --progress

# Prueba de restore (primero en staging, es destructivo)
bash scripts/restore.sh ~/backups/app/<timestamp>
```

Los backups del deploy (`pre-*`) viven en el mismo disco que producción: no son
una copia offsite.

## 5. Rotación de secretos

```bash
cd ~/app
cp .env .env.bak-$(date +%F) && chmod 600 .env.bak-*
openssl rand -base64 48    # nuevo SESSION_PASSWORD (invalida sesiones)
openssl rand -hex 16      # nuevo DB_PASSWORD (hex: seguro dentro de DATABASE_URL)
```

Después de editar `.env`:

```bash
docker compose -f docker-compose.prod.yml exec -T db \
  psql -U app -d app_db -c "ALTER USER app WITH PASSWORD '<nueva contraseña>';"
docker compose -f docker-compose.prod.yml up -d --force-recreate app
```

Rotá también: app password de SMTP, deploy keys de GitHub y auth keys de
Tailscale. `.env` y sus backups deben quedar en `600` y fuera del repositorio.

## 6. Cuenta de admin

El seed aborta en producción sin `SEED_ADMIN_PASSWORD` (sin admin por defecto).
Verificá que el `.env` desplegado la tenga, sin imprimir el valor:

```bash
grep -q '^SEED_ADMIN_PASSWORD=.\+' ~/app/.env && echo configurada || echo 'USA DEFAULT - cambiar'
```

Usá una contraseña larga y única, y cambiala desde el panel.

## 7. Deploy

- Automático: el workflow *Deploy* de GitHub Actions necesita los secrets
  `TS_AUTHKEY`, `HOMELAB_SSH_HOST`, `HOMELAB_SSH_USER`, `HOMELAB_SSH_KEY` y
  `HOMELAB_APP_DIR`.
- Manual: en el server, actualizá el espejo local y corré
  `bash scripts/deploy.sh <sha>` desde `~/app`. El script hace backup, build,
  migra si cambió el schema, healthcheck y rollback si falla.

Si el server hace pull desde un espejo bare local en vez de GitHub, actualizá
primero el espejo (`git fetch origin main:main` dentro del espejo) y dale una
deploy key de sólo lectura.

## 8. Monitoreo y logs

- Uptime Kuma / Healthchecks.io con alertas por email.
- Alerta de disco lleno (un disco lleno rompe PostgreSQL y Docker).
- Rotación de logs de Docker por servicio:

```yaml
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
```

## 9. Checklist periódica

Mensual:

- [ ] `docker compose pull && up -d`; rebuild de la imagen de la app.
- [ ] `npm audit --omit=dev` y actualización de dependencias.
- [ ] `scripts/check-sanitization.sh` antes de publicar cualquier cosa.
- [ ] Verificar que los backups estén fuera del server y `df -h` sano.

Trimestral:

- [ ] Prueba de restore desde un backup offsite.
- [ ] Rotar `SESSION_PASSWORD`, contraseña de la BD, de SMTP y auth keys.
- [ ] Revisar ACLs de Tailscale, deploy keys y secrets de GitHub.
- [ ] Revisar `docker compose ps`, `ufw status` y puertos abiertos.
