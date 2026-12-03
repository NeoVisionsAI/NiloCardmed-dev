# Auditoría — BLE + muestreo 24/7 (hospital)

Fecha de referencia: implementación perfil hospital + `sample_push` + modo bajo demanda.

## Objetivo operativo

| Requisito | Estado |
|-----------|--------|
| GATT BLE siempre publicado y recuperable | OK — ver §1 |
| Config móvil = misma BD que web | OK — `CommandRouter` compartido |
| Nilo-Node permanente: recibir imágenes | OK — push periódico o `sample_request` |
| Intervalo 60 s (automático) | OK — `sampling.interval_seconds > 0` |
| Intervalo 0 (solo bajo demanda) | OK — ver §3 |

---

## 1. Resiliencia Bluetooth (auto-levantado)

| Componente | Archivo | Comportamiento |
|------------|---------|----------------|
| **Publicación GATT** | `bluetooth/backends.py` | Hilo `bluezero` + LE advertisement; errores no matan el daemon |
| **Supervisor BLE** | `bluetooth/supervisor.py` | Cada ~30 s: salud GATT; reinicia publicación; refresca advertisement; no reinicia si hay cliente emparejando |
| **Keep discoverable** | `supervisor.py` + `service.ensure_adapter_visibility` | Vuelve a poner discoverable/pairable si BlueZ los apaga |
| **Reinicio en caliente** | `bluetooth/daemon_control.py` | GUI/BLE `bluetooth_restart` reinicia backend sin tumbar el proceso |
| **Arranque daemon** | `main.py` | Supervisor activo si `resilience.bluetooth_supervisor_enabled` |
| **Perfil Pi** | `configure_apply_hospital_ble_profile` | Fuerza flags en `credentials.env` |

**Host vs contenedor:** `NILOCARDMED_BLE_HOST_MINIMAL=true` — solo enciende adaptador en host; GATT vive en Docker (evita doble control).

**Riesgo residual:** un fallo catastrófico de BlueZ en el host puede requerir `systemctl restart bluetooth` o reinicio Docker; el supervisor reintenta dentro del contenedor.

---

## 2. Resiliencia muestreo / proceso

| Componente | Comportamiento |
|------------|----------------|
| `SamplerThreadSupervisor` | Reinicia el hilo del motor si muere |
| `ResilienceSupervisor` | WiFi, pending uploads, salud |
| `Watchdog` | Reinicio proceso si sampler colgado (**desactivado** en modo `interval_seconds=0`) |
| Push BLE | Excepciones capturadas; no abortan el ciclo de captura |

---

## 3. Modos de entrega de imágenes

### A) Periódico (`interval_seconds` ≥ 1)

1. `SamplerEngine` captura cada N segundos (ventana de monitorización respetada).
2. Si `nilo_node.ble_push_samples_enabled=true` y hay **cliente GATT con notify** → secuencia `sample_push` (metadata → chunks → complete).
3. Si no hay cliente → log debug; sin crash.
4. Cliente puede recuperar con `sample_latest_metadata` / `sample_latest_chunk`.

### B) Bajo demanda (`interval_seconds` = 0)

1. El hilo sampler **no captura solo**; marca ticks `on_demand`.
2. Nilo-Node (o móvil) envía:

```json
{"cmd":"sample_request","token":"…","push_ble":true,"id":"1"}
```

3. Respuesta: `success`, `capture_id`, `ble_push` (si hubo cliente).
4. Si `push_ble=false` o sin cliente: usar `sample_latest_*` o `camera_capture_*`.

### C) Pull manual (siempre disponible)

| Comando | Uso |
|---------|-----|
| `camera_capture_test` (mode `chunked`) | Foto puntual + chunks |
| `sample_latest_metadata` | Última muestra del sampler |
| `sample_latest_chunk` | Chunk por índice |

---

## 4. Configuración recomendada (hospital)

```env
NILOCARDMED_SAMPLING__INTERVAL_SECONDS=0    # defecto hospital; ≥1 para periódico automático
NILOCARDMED_NILO_NODE__BLE_PUSH_SAMPLES_ENABLED=true
NILOCARDMED_RESILIENCE__BLUETOOTH_SUPERVISOR_ENABLED=true
NILOCARDMED_RESILIENCE__BLUETOOTH_KEEP_DISCOVERABLE_ENABLED=true
NILOCARDMED_RESILIENCE__PAUSE_SAMPLING_WITHOUT_WIFI=false
```

WiFi hospital opcional (STA); muestreo y BLE **no dependen** del AP de aprovisionamiento.

---

## 5. Checklist pre-commit / campo

- [ ] `./status.sh` → contenedor Up, BLE Powered
- [ ] `python -m nilocardmed.main bluetooth diag` dentro del contenedor
- [ ] `auth` + `ping` desde cliente bleak
- [ ] Periódico: cliente conectado recibe `sample_push` tras el intervalo
- [ ] Bajo demanda: `sampling_set_interval` → `0`, luego `sample_request`
- [ ] Cortar BLE del Node y reconectar — GATT sigue anunciando (< 2 min)

---

## 6. Documentación de integración

- [`BLE_ESPECIFICACION_INTEGRACION.md`](./BLE_ESPECIFICACION_INTEGRACION.md) — contrato GATT + roles
- [`BLUETOOTH_PROTOCOL.md`](./BLUETOOTH_PROTOCOL.md) — catálogo de comandos
- [`MENSAJE_AGENTE_NILONODE_BLE_PROVISIONING.md`](./MENSAJE_AGENTE_NILONODE_BLE_PROVISIONING.md) — guía larga NILO-Node

---

## 7. Cambios aplicados en esta auditoría

1. `interval_seconds` admite **0** (on-demand).
2. Comando **`sample_request`** (+ alias `sample_on_demand`, `request_sample`).
3. Push BLE solo en ciclos **periódicos** automáticos; bajo demanda controla el cliente (`push_ble`).
4. **Watchdog** ignora modo on-demand (evita falsos reinicios).
5. **`push_json_notify`** con try/except (fallo notify no tumba hilos).
6. `device_status` / `sampling_get` exponen `mode`: `periodic` | `on_demand`.