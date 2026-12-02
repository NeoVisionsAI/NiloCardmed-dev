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

## Un solo comando al día a día: `pi-ready.sh`

**Primera vez en Pi nueva:** `sudo ./update.sh` (asistente + imagen GHCR + systemd).

**Cada arranque o prueba:**

```bash
cd ~/nilocardmed-pi
./pi-ready.sh
```

Eso deja **todo operativo**: contenedor Docker, **HTTP** (configuración en el navegador), **Bluetooth** (NiloNode por BLE). Si hay monitor, abre Chromium con la web.  
WiFi hospital, CardMed, cámara, muestreo → **solo en la GUI web** (o por BLE desde NiloNode).

```bash
./pi-ready.sh --no-browser   # sin abrir navegador
./update.sh ready            # alias de pi-ready.sh
```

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

## No esperar 15–40 min de GitHub Actions

| Qué cambiaste | Qué hacer en la Pi (minutos, no Actions) |
|---------------|------------------------------------------|
| Solo `deploy/pi-ghcr/*` (scripts, pi-ready) | `./bootstrap.sh` → `./pi-ready.sh` |
| Código Python / Dockerfile | **`./update.sh build-local`** (build **nativo** en la Pi) |
| Imagen ya publicada en GHCR | `./update.sh image` (pull) |

El workflow **Publish GHCR** **no se dispara** si el push solo toca docs, tests, markdown o `deploy/pi-ghcr/`.  
Para publicar imagen en registry: cambia `nilocardmed/` o lanza **Actions → Publish GHCR → Run workflow**.

```bash
# Tras cambiar código en GitHub (o en el clone de la Pi):
./update.sh build-local
./pi-ready.sh
```

### Tiempos del `docker build` en la Pi (normal)

| Situación | Tiempo (Pi Zero 2 W) |
|-----------|----------------------|
| **Primera build** o cambio de `requirements.txt` / deps BLE | **8–15 min** (apt + compilar dbus/PyGObject/Pillow) |
| Solo cambios en `nilocardmed/*.py` | **~1–3 min** (capa final; no recompila BLE) |
| **Iteración rápida** (sin rebuild) | **`./build-on-pi.sh --live`** → editas código y `docker compose restart nilocardmed` |

5 minutos dentro del paso `RUN pip / install-ble-deps` o `apt-get` en la **primera** build es esperable; no es lo mismo que esperar GitHub Actions.

## Día a día (imagen GHCR ya en registry)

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
