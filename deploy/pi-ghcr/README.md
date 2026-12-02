# NiloCardmed — despliegue Pi vía GHCR

Patrón [docs/09.ghcr_vm_deploy_standard.md](../../docs/09.ghcr_vm_deploy_standard.md), adaptado a **Raspberry Pi 4B** (Raspberry Pi OS 64-bit, `aarch64`).

## Desarrollo en Pi 4 — sin 10 min entre cambios

```bash
cd ~/nilocardmed-pi
./bootstrap.sh   # si faltan scripts nuevos
./update.sh fast # git pull + monta código + restart (~10 s por iteración)
./pi-ready.sh
```

**Solo una vez** en la Pi (o cuando cambien `requirements.txt` / Dockerfile): `./update.sh build` o la primera `./update.sh fast` (pull GHCR o build).

**Cada cambio de código** (`nilocardmed/*.py`): push en GitHub → en la Pi `git pull` + `./fast-deploy.sh` — **no vuelvas a ejecutar `build-local`**.

Desarrollo desde el PC con el repo en la Pi:

```bash
./fast-deploy.sh --src /ruta/al/clone --no-pull
```

## Pi nueva — un solo script (`go.sh`)

```bash
mkdir -p ~/nilocardmed-pi && cd ~/nilocardmed-pi
curl -fsSL "https://raw.githubusercontent.com/NeoVisionsAI/NiloCardmed-dev/main/deploy/pi-ghcr/go.sh" -o go.sh
chmod +x go.sh
./go.sh
```

Eso hace: **curl** si falta, **Docker + Compose** (`get.docker.com` si hace falta), scripts, host (BLE, sin AP), asistente si falta, datos en `/var/lib/nilocardmed`, pull GHCR, contenedor y pi-ready. No hace falta instalar Docker a mano.

Otra Pi o actualizar todo: vuelve a ejecutar `./go.sh`. Cambios solo de código: `./update.sh fast`.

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

| Qué cambiaste | Qué hacer en la Pi |
|---------------|-------------------|
| Código Python (`nilocardmed/`) | **`./update.sh fast`** (~10 s; sin docker build) |
| Solo `deploy/pi-ghcr/*` | `./bootstrap.sh` → `./pi-ready.sh` |
| `requirements.txt` / Dockerfile / deps BLE | **`./update.sh build`** (una vez; ~3–8 min en Pi 4) |
| Imagen publicada en GHCR | `./update.sh image` (pull) |

El workflow **Publish GHCR** **no se dispara** si el push solo toca docs, tests, markdown o `deploy/pi-ghcr/`.  
Para publicar imagen en registry: cambia `nilocardmed/` o lanza **Actions → Publish GHCR → Run workflow**.

Tras reinstall systemd (`sudo ./install-host.sh`), el servicio usa `compose.sh` y respeta el modo live en `credentials.env`.

## Día a día (imagen GHCR ya en registry)

```bash
./update.sh image
```

## Comandos update.sh

| Comando | Acción |
|---------|--------|
| **`./update.sh fast`** | **recomendado**: código montado + restart (~10 s) |
| `./update.sh` / `all` | bootstrap + configure (1ª vez) + host + deploy |
| `./update.sh build` | rebuild imagen solo si cambian deps |
| `./update.sh image` | solo `docker pull` + `up` |
| `./update.sh scripts` | bootstrap + host (AP, permisos) |
| `./update.sh configure` | menú cambios |
| `./update.sh wizard` | asistente completo otra vez |

Ver [docs/10.ghcr_pi_deploy.md](../../docs/10.ghcr_pi_deploy.md).
