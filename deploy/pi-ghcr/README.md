# NiloCardmed — despliegue Pi vía GHCR

Patrón [docs/09.ghcr_vm_deploy_standard.md](../../docs/09.ghcr_vm_deploy_standard.md), adaptado a **Raspberry Pi Zero 2 W**.

## Primera instalación (sin editar ficheros a mano)

```bash
sudo apt update && sudo apt install -y docker.io docker-compose-plugin curl
sudo usermod -aG docker "$USER"
# cerrar sesión SSH y volver

mkdir -p ~/nilocardmed-pi && cd ~/nilocardmed-pi
curl -fsSL "https://raw.githubusercontent.com/NeoVisionsAI/NiloCardmed-dev/main/deploy/pi-ghcr/bootstrap.sh" -o bootstrap.sh
chmod +x bootstrap.sh
./bootstrap.sh

# Un solo comando: descarga scripts, asistente interactivo, host AP, contenedor
sudo ./update.sh
```

El asistente (`configure.sh`) te pedirá:

| Dato | Uso |
|------|-----|
| **ID dispositivo** | Personalizado o aleatorio → `NiloCardmed-xxxx`, SER |
| **Contraseña** | WiFi AP `Nilocardmed-Config-xxxx` + login web |
| **URL SER** | Opcional (CardMed / subida) |
| **Nilo-Node health** | Opcional (URL base `/health`) |
| **Intervalo captura** | Segundos entre fotos (default 60) |

Todo queda en `credentials.env` (chmod 600). No hace falta abrir `.env` manualmente.

GUI: **http://192.192.192.192:8080/**

## Un comando: BLE listo + GUI en el monitor

Tras la primera instalación:

```bash
cd ~/nilocardmed-pi
./bootstrap.sh          # trae pi-ready.sh (una vez)
chmod +x pi-ready.sh
./pi-ready.sh             # BLE encendido + GATT en contenedor + abre Chromium si hay escritorio
# o
./update.sh ready
```

| Comando | Qué hace |
|---------|----------|
| `./pi-ready.sh` | BLE listo para emparejar + comprueba HTTP + navegador |
| `./pi-ready.sh ble` | Solo Bluetooth (alias, discoverable, `NILOCARDMED_BLUETOOTH__ENABLED=true`) |
| `./pi-ready.sh web` | Solo la web de configuración |
| `./pi-ready.sh web --local` | En la Pi con monitor: **http://127.0.0.1:8080/** (bind en todas las interfaces) |
| `./pi-ready.sh status` | Estado rápido |

Contraseña de login: la del asistente (también vale para BLE `auth`).

## Cambiar configuración después

```bash
cd ~/nilocardmed-pi
./update.sh configure    # menú interactivo
# o
./configure.sh --menu
sudo systemctl restart nilocardmed-wifi-ap   # si cambiaste contraseña AP
./update.sh image        # recrear contenedor con nuevo env
```

## Arranque automático (systemd)

Tras `sudo ./install-host.sh`, quedan habilitados:

| Unidad | Función |
|--------|---------|
| `nilocardmed-wifi-ap.service` | AP WiFi en el host |
| `nilocardmed.service` | `docker compose up` al boot; `Restart=on-failure` si falla el arranque |

El contenedor tiene además `restart: unless-stopped` en `compose.yaml` (Docker reinicia el proceso si muere).

```bash
sudo systemctl status nilocardmed nilocardmed-wifi-ap
```

## Día a día (solo nueva imagen GHCR)

```bash
./update.sh image
```

## Comandos update.sh

| Comando | Acción |
|---------|--------|
| `./update.sh` / `all` | bootstrap + configure (1ª vez) + host + deploy |
| `./update.sh image` | solo `docker pull` + `up` |
| `./update.sh scripts` | bootstrap + host (AP, permisos) |
| `./update.sh configure` | menú cambios |
| `./update.sh wizard` | asistente completo otra vez |

Ver [docs/10.ghcr_pi_deploy.md](../../docs/10.ghcr_pi_deploy.md).
