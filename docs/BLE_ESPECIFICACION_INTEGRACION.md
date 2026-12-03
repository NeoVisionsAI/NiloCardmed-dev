# Especificación Bluetooth — NiloCardmed (hospital)

Documento de referencia para **integrar dispositivos externos** con NiloCardmed en Raspberry Pi **sin WiFi de aprovisionamiento**.

| Rol | Dispositivo | Uso BLE | Duración |
|-----|-------------|---------|----------|
| **Periférico (servidor)** | Raspberry Pi + NiloCardmed | Publica GATT + JSON | Siempre |
| **Central provisionamiento** | Móvil / tablet | Configuración puntual | Temporal |
| **Central operación** | Nilo-Node | Config + recepción de muestras | Permanente |

La **misma base de configuración** (`/data/config.json` + secretos) se usa para web (`POST /api/command`) y BLE (write JSON en RX).

---

## 1. Perfil hospital (despliegue Pi)

Tras `./go.sh` / `./pi-ready.sh` se aplican variables en `credentials.env`:

| Variable | Valor típico | Efecto |
|----------|--------------|--------|
| `NILOCARDMED_BLUETOOTH__ENABLED` | `true` | GATT activo |
| `NILOCARDMED_BLE_HOST_MINIMAL` | `true` | Host solo enciende BT; GATT en Docker |
| `NILOCARDMED_RESILIENCE__BLUETOOTH_SUPERVISOR_ENABLED` | `true` | Reinicia GATT si cae |
| `NILOCARDMED_RESILIENCE__BLUETOOTH_KEEP_DISCOVERABLE_ENABLED` | `true` | Mantiene discoverable |
| `NILOCARDMED_RESILIENCE__PAUSE_SAMPLING_WITHOUT_WIFI` | `false` | Muestreo sin WiFi hospital |
| `NILOCARDMED_NILO_NODE__BLE_PUSH_SAMPLES_ENABLED` | `true` | Push JPEG al cliente conectado |
| `NILOCARDMED_HTTP__ENABLED` | `true` | Web en monitor/LAN (opcional) |
| `NILOCARDMED_HTTP__BIND_AP_ONLY` | `false` | HTTP en `127.0.0.1` / LAN |

**Resiliencia BLE:** `BluetoothSupervisor` cada ~30 s comprueba salud GATT; si falla el hilo BlueZ o el anuncio LE, reinicia publicación (con cooldown).

---

## 2. Capa GATT (Nordic UART)

| Elemento | UUID por defecto | Dirección |
|----------|------------------|-----------|
| **Servicio** | `6e400010-b5a3-f393-e0a9-e50e24dcca9e` | — |
| **RX** (cliente → Pi) | `6e400011-b5a3-f393-e0a9-e50e24dcca9e` | Write / Write Without Response |
| **TX** (Pi → cliente) | `6e400012-b5a3-f393-e0a9-e50e24dcca9e` | Notify (+ Read opcional) |

Override vía `NILOCARDMED_BLUETOOTH__SERVICE_UUID`, `__RX_CHARACTERISTIC_UUID`, `__TX_CHARACTERISTIC_UUID`.

### Flujo cliente

1. Escanear por **nombre** (`NILOCARDMED_BLUETOOTH__DEVICE_NAME`, p. ej. `NiloCardmed-234f49a8`).
2. Conectar GATT.
3. **Suscribirse a notificaciones** en TX.
4. Escribir JSON en RX.
5. Leer respuestas en notificaciones TX (reenso framing si aplica).

---

## 3. Protocolo JSON (comandos)

Mismo contrato que la web. Ver también [`BLUETOOTH_PROTOCOL.md`](./BLUETOOTH_PROTOCOL.md) y [`MENSAJE_AGENTE_NILONODE_BLE_PROVISIONING.md`](./MENSAJE_AGENTE_NILONODE_BLE_PROVISIONING.md).

### Petición

```json
{
  "cmd": "nombre_comando",
  "id": "correlación-opcional",
  "token": "opcional-tras-auth",
  "clave": "valor"
}
```

Parámetros en **raíz** del objeto (no obligatorio wrapper `payload`).

### Respuesta

```json
{
  "ok": true,
  "cmd": "nombre_comando",
  "id": "...",
  "data": { }
}
```

### Autenticación

```json
{"cmd":"auth","password":"cardmed0","id":"1"}
```

→ `data.token` para comandos protegidos. Contraseña: `NILOCARDMED_CONNECTION_PASSWORD` o `NILOCARDMED_BLUETOOTH__PASSWORD`.

Comandos sin token: `auth`, `ping` (lista en `allowed_commands_without_auth`).

---

## 4. Móvil — configuración temporal

Objetivo: mismo alcance que la GUI web (una vez).

| Paso | Acción |
|------|--------|
| 1 | Scan + connect |
| 2 | `auth` |
| 3 | Comandos de configuración (persisten en `config.json`) |
| 4 | Desconectar |

**Comandos habituales:** `device_status`, `sampling_get`, `sampling_set_interval`, `wifi_scan`, `wifi_connect`, `camera_*`, `cardmed_*`, `bluetooth_get`, `health_status`.

Lista completa: `commands_list` tras `auth`.

---

## 5. Nilo-Node — enlace permanente + muestreo

### 5.1 Conexión

Nilo-Node debe:

1. Mantener **conexión GATT** (o reconectar con backoff).
2. Mantener **notify TX** activo.
3. Serializar comandos (cola única por enlace).

### 5.2 Push espontáneo de muestras (`sample_push`)

Cuando `nilo_node.ble_push_samples_enabled=true` y hay **cliente con notify**, tras cada ciclo de muestreo el Pi envía **notificaciones no solicitadas** (mismo formato JSON):

**1) Metadata**

```json
{
  "ok": true,
  "cmd": "sample_push",
  "event": "metadata",
  "data": {
    "capture_id": "a1b2c3d4e5f6",
    "size_bytes": 84521,
    "sha256": "...",
    "chunk_size": 200,
    "total_chunks": 423,
    "captured_at": "2026-12-03T10:15:00+00:00",
    "kind": "sampler",
    "device_path": "/dev/video0"
  }
}
```

**2) Chunks** (uno notify por chunk)

```json
{
  "ok": true,
  "cmd": "sample_push",
  "event": "chunk",
  "data": {
    "capture_id": "a1b2c3d4e5f6",
    "index": 0,
    "total_chunks": 423,
    "chunk_size": 200,
    "chunk_base64": "..."
  }
}
```

**3) Complete**

```json
{
  "ok": true,
  "cmd": "sample_push",
  "event": "complete",
  "data": {
    "capture_id": "a1b2c3d4e5f6",
    "total_chunks": 423
  }
}
```

### 5.3 Pull de respaldo

Si se pierde un push:

| Comando | Uso |
|---------|-----|
| `sample_latest_metadata` | Metadata de la última muestra del sampler |
| `sample_latest_chunk` | `{"index": 0, "capture_id": "..."}` |

Misma estructura de chunks que `camera_capture_chunk`.

### 5.4 Modo periódico vs bajo demanda

| `sampling.interval_seconds` | Comportamiento |
|-----------------------------|----------------|
| **≥ 1** (p. ej. 60) | Captura automática cada N s + `sample_push` si hay cliente |
| **0** | Sin capturas automáticas; el cliente pide con `sample_request` |

**Bajo demanda:**

```json
{"cmd":"sample_request","token":"…","push_ble":true,"id":"10"}
```

Respuesta incluye `success`, `capture_id`, `ble_push`. Si falla el push, usar `sample_latest_metadata` / `sample_latest_chunk`.

Cambiar modo:

```json
{"cmd":"sampling_set_interval","interval_seconds":0,"token":"…"}
```

→ `mode: "on_demand"`. Para volver a 60 s: `interval_seconds: 60`.

### 5.5 Configuración vía BLE

Nilo-Node puede usar los mismos comandos que el móvil para ajustar intervalo (`sampling_set_interval`), ventana, cámara, etc.

---

## 6. Framing (respuestas grandes)

Si un JSON supera el MTU (~512 B por defecto), cada notify lleva un frame:

```json
{"t":"f","i":0,"n":12,"d":"fragmento utf-8..."}
```

Reensamblar por `i`/`n`. Ver `BLUETOOTH_PROTOCOL.md` § Framing.

---

## 7. Servicios lógicos (mapa funcional)

| Área | Comandos BLE |
|------|----------------|
| Auth / meta | `auth`, `ping`, `commands_list` |
| Dispositivo | `device_status`, `system_info`, `health_status`, `events_list` |
| Cámara | `camera_list`, `camera_set_device`, `camera_capture_test`, `camera_capture_chunk` |
| Muestreo | `sampling_get`, `sampling_set_interval`, `sampling_set_window`, `sampler_history`, `sample_latest_*` |
| WiFi STA | `wifi_scan`, `wifi_connect`, `wifi_status`, `wifi_disconnect`, `wifi_test` |
| CardMed | `cardmed_get`, `cardmed_configure`, `cardmed_test`, `cardmed_scan_qr` |
| Bluetooth Pi | `bluetooth_get`, `bluetooth_status`, `bluetooth_restart` |
| Nilo-Node | `nilo_node_health` (WiFi opcional) + eventos `sample_push` |
| Almacenamiento | `storage_status` |
| Tiempo | `time_get`, `time_sync` |

---

## 8. Implementación cliente (referencia)

- **Python (Nilo-Node / scripts):** [bleak](https://bleak.readthedocs.io/) — `BleakClient`, `start_notify(tx_uuid)`, `write_gatt_char(rx_uuid, data)`.
- **Android / Web Bluetooth:** filtrar por `namePrefix` o `serviceUuid`.

No usar el stack de audio/micrófonos Bluetooth del Node para este flujo.

---

## 9. Pruebas mínimas

| Prueba | Criterio |
|--------|----------|
| Scan | Aparece `NiloCardmed-*` |
| `auth` + `ping` | `ok: true` |
| `sampling_set_interval` | Persiste en `config.json` |
| Muestreo + cliente conectado | Recibir secuencia `sample_push` metadata/chunk/complete |
| Cortar GATT | Supervisor reinicia en < 2 min (logs `bluetooth_reinicio`) |

En el Pi: `python -m nilocardmed.main bluetooth diag`

---

## 10. Documentos relacionados

- [`BLUETOOTH_PROTOCOL.md`](./BLUETOOTH_PROTOCOL.md) — catálogo y ejemplos de comandos
- [`MENSAJE_AGENTE_NILONODE_BLE_PROVISIONING.md`](./MENSAJE_AGENTE_NILONODE_BLE_PROVISIONING.md) — guía larga para implementar el cliente en NILO-Node
- [`deploy/pi-ghcr/README.md`](../deploy/pi-ghcr/README.md) — despliegue `./go.sh`

---

## 11. Resumen para integradores

1. **Pi** = periférico GATT UART + JSON; BLE siempre vigilado por supervisor.
2. **Móvil** = central temporal; `auth` + comandos = misma config que la web.
3. **Nilo-Node** = central permanente; escucha `sample_push` tras cada captura programada; comandos `sample_latest_*` como respaldo.
4. Contraseña y UUIDs vienen del wizard Pi (`credentials.env` / etiqueta del dispositivo).