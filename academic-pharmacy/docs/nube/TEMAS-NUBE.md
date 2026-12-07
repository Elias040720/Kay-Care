# Kay Care Farmacia — temas de Computación en la Nube aplicados

> PROYECTO ACADÉMICO — TIENDA DEMOSTRATIVA — NO SE REALIZAN VENTAS REALES

Este documento relaciona cada tema del curso con lo que **está implementado y funcionando** en Kay Care Farmacia y con su evidencia. Distingue tres niveles:

- **Desplegado:** existe en Azure y se puede mostrar en vivo.
- **Probado:** se ejecutó y la salida real está en `docs/evidence/nube/`.
- **Diseñado:** está definido (Terraform o diagrama) pero no se desplegó, para no gastar crédito.

**Entorno real:** VM `kcf-expo-vm` en Azure (`northcentralus`, grupo `kaycare-farmacia-expo-rg`, suscripción Azure for Students).
Tienda: <http://kaycare-farmacia.northcentralus.cloudapp.azure.com>. Pruebas ejecutadas el 7-dic-2026.

## Resumen

| # | Tema | Qué se aplicó en la farmacia | Nivel | Evidencia |
|---|---|---|---|---|
| 1 | Gerenciamiento de máquinas virtuales | App `scripts/kcf-vm-manager.ps1`: 16 operaciones sobre la VM | Desplegado y probado | `estado.txt`, `metricas.txt` |
| 2 | Almacenamiento en la nube | Azure Blob Storage con respaldos diarios de PostgreSQL, sin claves, ciclo de vida de 7 días | Desplegado y probado | `respaldo.txt`, `respaldos.txt`, `restaurar.txt` |
| 3 | Plataformas basadas en contenedores | 3 servicios Docker (nginx, API Laravel, PostgreSQL) endurecidos | Desplegado | `contenedores.txt` |
| 4 | Modelos de programación en la nube | IaaS + contenedores; API REST sin estado, configuración por entorno, idempotencia | Desplegado | este documento, §4 |
| 5 | Topología de la red | VNet, subred, NSG, IP pública, redes Docker web/data | Desplegado | diagrama G |
| 6 | Infraestructura de la nube | Región, grupo de recursos, VM, disco administrado, identidad, Storage, Monitor | Desplegado | diagramas G y H |
| 7 | Máquinas virtuales | Ubuntu 24.04, `Standard_B2ats_v2`, cloud-init, apagado automático | Desplegado | `estado.txt` |
| 8 | Orquestación de la nube | Docker Compose (dependencias, salud, reinicio, réplicas) + Azure Resource Manager | Desplegado y probado | `escalado-3-replicas.txt` |
| 9 | Monitoreo de la nube | Azure Monitor (métricas + alerta por correo) y monitoreo de contenedores | Desplegado y probado | `metricas.txt`, `alertas.txt` |
| 10 | Escalabilidad y elasticidad | Horizontal (1→3 réplicas), vertical (cambio de tamaño), elástica (apagado/encendido; autoscale en HA) | Probado (horizontal); diseñado (autoscale) | `escalado-3-replicas.txt`, diagrama J |
| 11 | Arquitectura de la nube | Arquitectura por capas IaaS hoy, evolución PaaS diseñada | Desplegado y diseñado | diagrama H |
| 12 | Tolerancia a fallas | Inyección de fallos: 0 caídas con 3 réplicas; respaldo y restauración verificados | Probado | `fallas-3-replicas.txt`, `fallas-1-replica.txt` |
| 13 | Gestión de centros de datos empresariales | Diseño de CPD para una cadena de farmacias: redundancia, energía, clima, seguridad, NOC | Diseñado | diagrama I |
| 14 | Solución física y en la nube | Diseño híbrido: CPD local + Azure como sitio de recuperación | Diseñado | diagrama I |

Las evidencias están en `docs/evidence/nube/` y los diagramas en `docs/diagrams/export/` (G, H, I y J, en SVG y PNG).

---

## 1. Aplicación de gerenciamiento de máquinas virtuales

**Qué es:** administrar el ciclo de vida, el rendimiento y la operación de las VMs desde una herramienta, sin entrar al portal para cada acción.

**En la farmacia:** `scripts/kcf-vm-manager.ps1` es una aplicación de consola (menú interactivo o `-Accion` para automatizar). Usa Azure CLI dentro de Docker, igual que MOVA, sin instalar nada en Windows. La sesión se guarda en el volumen `kcf-azure-cli`.

| Opción | Operación | Cómo lo hace |
|---|---|---|
| 1 | Estado de la VM | `az vm show -d` + `az disk show` + regla de apagado |
| 2–4 | Encender, apagar (desasignar), reiniciar | `az vm start` / `deallocate` / `restart` |
| 5 | Cambiar tamaño (escalado vertical) | `az vm resize` (B2ats_v2 → B2s → B2ms) |
| 6 | Métricas | `az monitor metrics list` (CPU, memoria, red) |
| 7 | Alertas | `az monitor metrics alert list` |
| 8 | Contenedores y consumo | `kcf-status` dentro de la VM |
| 9 | Escalar la API | `kcf-scale N` dentro de la VM |
| 10 | Prueba de tolerancia a fallas | `kcf-chaos` dentro de la VM |
| 11–13 | Respaldar, listar, probar restauración | `kcf-backup`, `kcf-restore-test` |
| 14 | Ver la base de datos | `kcf-db-ver` |
| 15 | Snapshot incremental del disco | `az snapshot create --incremental` |
| 16 | Instalar herramientas en la VM | empaqueta `infra/vm/` y lo instala con `az vm run-command` |

Las operaciones dentro de la VM usan **Run Command** de Azure: el agente de la VM las ejecuta sin abrir el puerto SSH. El puerto 22 sigue cerrado en el NSG.

```powershell
cd academic-pharmacy
.\scripts\kcf-vm-manager.ps1                 # menú
.\scripts\kcf-vm-manager.ps1 -Accion estado  # sin menú
```

Salida real (`docs/evidence/nube/estado.txt`):

```text
estado       : VM running
tamano       : Standard_B2ats_v2
region       : northcentralus
imagen       : ubuntu-24_04-lts
ip_publica   : 20.221.240.127
ip_privada   : 10.0.0.4
identidad    : SystemAssigned
Disco del sistema: 64 GB (Premium_LRS)
Apagado automatico diario: 0459 UTC (23:59 hora de Lima)
```

## 2. Almacenamiento en la nube

**Qué es:** guardar datos en servicios gestionados, duraderos y accesibles por API, en lugar de discos locales.

**En la farmacia:** se usan tres tipos de almacenamiento.

| Tipo | Recurso | Uso |
|---|---|---|
| Bloque | Disco administrado Premium SSD P6 de 64 GB | Sistema operativo, imágenes Docker y volumen de PostgreSQL |
| Objetos | Storage account `kcfexpo17736`, contenedor `respaldos-bd` | Respaldos comprimidos de la base de datos |
| Volúmenes de contenedor | `pharmacy_pgdata`, `pharmacy_storage` | Datos persistentes de PostgreSQL y archivos subidos desde `/admin` |

Seguridad de la cuenta de almacenamiento:
- **Sin claves de acceso:** `allowSharedKeyAccess=false`. Solo se entra con identidades de Microsoft Entra ID.
- **Sin acceso público:** `allowBlobPublicAccess=false`, solo HTTPS y TLS 1.2 como mínimo.
- **Identidad administrada:** la VM tiene una identidad asignada por el sistema con el rol **Storage Blob Data Contributor solo sobre esa cuenta** (privilegio mínimo). `kcf-backup` pide el token a IMDS (`169.254.169.254`) y sube el archivo con la API REST de Blob; no hay contraseñas en la VM.
- **Ciclo de vida:** una regla borra los respaldos con más de 7 días, para que el costo no crezca.
- **Programación:** `cron` ejecuta el respaldo diario a las 12:00 hora de Lima.

Evidencia real:

```text
1/3 pg_dump de kaycare_pharmacy (contenedor kaycare-pharmacy-db-1)...    12K comprimido
2/3 subiendo a https://kcfexpo17736.blob.core.windows.net/respaldos-bd/kaycare_pharmacy-20261207T043258Z.sql.gz con la identidad administrada...
RESPALDO OK: kaycare_pharmacy-20261207T043258Z.sql.gz

Respaldo: kaycare_pharmacy-20261207T043258Z.sql.gz
  Produccion : 21 pedidos, 24 productos, 766 unidades
  Restaurada : 21 pedidos, 24 productos, 766 unidades
RESTAURACION OK (base temporal eliminada)
```

## 3. Plataformas basadas en contenedores

**Qué es:** empaquetar cada componente con sus dependencias en una imagen que corre igual en cualquier host.

**En la farmacia:** `docker-compose.yml` define tres servicios, y la VM ejecuta exactamente las mismas imágenes que en local.

| Servicio | Imagen base | Endurecimiento |
|---|---|---|
| `frontend` | `nginx-unprivileged:1.27-alpine` + SPA Vue compilada | sin root, sistema de archivos de solo lectura, `cap_drop: ALL` |
| `backend` | `frankenphp:1-php8.3-alpine` + Laravel 12 | sin root (uid 10001), solo lectura, `no-new-privileges` |
| `db` | `postgres:16-alpine` | red interna sin salida, sin puerto publicado, `scram-sha-256` |

Cada imagen se construye en varias etapas (`composer` y `node` solo compilan; la imagen final no lleva herramientas de compilación). La CI (`pharmacy-ci.yml`) construye las imágenes y ejecuta smoke y concurrencia en cada cambio.

## 4. Modelos de programación en la nube

**Modelos de servicio usados:**

| Modelo | Dónde |
|---|---|
| **IaaS** | La VM: nosotros administramos el SO, Docker y la aplicación |
| **CaaS** (contenedores) | Docker Compose sobre la VM; Container Apps en el diseño HA |
| **PaaS** | Blob Storage, Azure Monitor; PostgreSQL Flexible en el diseño HA |
| **SaaS** (para el usuario final) | La tienda en el navegador |

**Principios de programación para la nube aplicados en el código:**
- **API REST sin estado:** cualquier réplica atiende cualquier petición. La sesión y la caché viven en PostgreSQL (`SESSION_DRIVER=database`, `CACHE_STORE=database`), por eso se puede escalar a N réplicas (§10).
- **Configuración por variables de entorno** (estilo 12-factor): la misma imagen sirve en local, en la VM y en Container Apps; solo cambian `APP_URL`, la base de datos y los orígenes permitidos.
- **Idempotencia:** el checkout exige la cabecera `Idempotency-Key`, así que un reintento por un corte de red no duplica el pedido.
- **Concurrencia segura:** transacción con bloqueo de filas al descontar stock; la prueba de concurrencia no sobrevende.
- **Límite de peticiones:** en la prueba de carga, 28 de 150 peticiones recibieron `429 Too Many Requests`. El contador está en la base compartida, así que el límite se respeta aunque haya 3 réplicas.
- **Endpoints de salud** (`/api/v1/store/health`, `/healthz`), que usan Docker y el escalado.
- **Infraestructura como código:** `infra/vm/cloud-init.yaml` (la VM se recrea con un comando), Terraform para DEMO y HA, y scripts versionados en `infra/vm/bin/`.

## 5. Topología de la red

![Topología de red](../diagrams/export/g-topologia-red-vm.png)

| Capa | Elemento real | Configuración |
|---|---|---|
| Borde | IP pública Standard estática + DNS `kaycare-farmacia.northcentralus.cloudapp.azure.com` | — |
| Filtrado | NSG `kcf-expo-vmNSG` | solo `80/TCP` entrante (regla `open-port-80`, prioridad 900); todo lo demás denegado; SSH cerrado |
| Red virtual | `kcf-expo-vmVNET` `10.0.0.0/16` | subred `kcf-expo-vmSubnet` `10.0.0.0/24`; NIC con IP privada `10.0.0.4` |
| Dentro de la VM | red Docker `web` (bridge) | `frontend` publica `80→8080`; el `backend` está en ambas redes |
| Dentro de la VM | red Docker `data` (`internal: true`) | PostgreSQL sin salida a Internet ni puerto publicado |
| Servicios de Azure | IMDS, Blob Storage por HTTPS, Azure Monitor | por la red troncal de Azure |

Defensa en profundidad: aunque el NSG fallara, PostgreSQL no tiene ningún puerto expuesto en la VM.

## 6. Infraestructura de la nube

![Arquitectura en la nube](../diagrams/export/h-arquitectura-nube-vm.png)

Recursos reales en `kaycare-farmacia-expo-rg`:

| Recurso | Nombre | Para qué |
|---|---|---|
| Máquina virtual | `kcf-expo-vm` | Cómputo |
| Disco administrado | `kcf-expo-vm_OsDisk_1_…` (P6, 64 GB) | Almacenamiento en bloque |
| Interfaz de red, VNet, NSG, IP pública | `kcf-expo-vm*` | Red |
| Identidad administrada | asignada por el sistema a la VM | Autenticación sin claves |
| Storage account | `kcfexpo17736` | Respaldos |
| Grupo de acciones | `kcf-ag-correo` | Notificación por correo |
| Alerta de métrica | `kcf-alerta-cpu-80` | Monitoreo |
| Programación de apagado | `shutdown-computevm-kcf-expo-vm` | Ahorro |

Todos llevan las etiquetas `proyecto=kaycare-farmacia` y `uso=exposicion-academica`. Se borran juntos eliminando el grupo de recursos.

## 7. Máquinas virtuales

- **Tamaño:** `Standard_B2ats_v2` (2 vCPU AMD, 1 GiB, serie B con créditos de CPU *burstable*). Es uno de los tamaños con 750 h gratuitas en la oferta de estudiante.
- **SO:** Ubuntu Server 24.04 LTS, con autenticación solo por llave SSH; no hay acceso por contraseña.
- **Aprovisionamiento automático:** `cloud-init` instala Docker, crea 2 GB de swap, descarga el código, genera secretos aleatorios dentro de la VM y levanta la tienda. La VM pasa de vacía a sirviendo la tienda sin intervención manual.
- **Optimización de costo:** apagado automático diario a las 23:59 (Lima). La VM queda *desasignada* y no cobra cómputo.
- **Diagnóstico de arranque** gestionado activado (captura de consola para depurar fallos de arranque).
- **Consumo medido** (`contenedores.txt`): 384 de 836 MB de RAM con 2 réplicas de la API; disco al 12 %.

## 8. Orquestación de la nube

Dos niveles de orquestación:

1. **Contenedores (Docker Compose):**
   - **Orden de arranque por salud:** `depends_on` con `condition: service_healthy` hace que la API espere a PostgreSQL y nginx espere a la API.
   - **Healthchecks** en los tres servicios y `restart: unless-stopped`, para reiniciarlos solos.
   - **Réplicas:** `docker compose --scale backend=N`.
   - **Descubrimiento de servicios:** nginx resuelve `backend` con el DNS de Docker cada 10 s (`resolver … valid=10s`), así que las réplicas nuevas reciben tráfico sin reiniciar nginx.
   - **Migraciones con bloqueo** (`migrate --isolated`), para que varias réplicas no migren a la vez.
2. **Recursos de Azure (Azure Resource Manager):** la app de gestión orquesta el ciclo de vida de la VM y ejecuta tareas dentro de ella con Run Command; `cloud-init` orquesta el primer arranque.

**Diseño HA:** Azure Container Apps (Kubernetes gestionado con KEDA) con 3–10 réplicas de la API y escalado por peticiones HTTP, definido en `infra/terraform/environments/ha`.

## 9. Monitoreo de la nube

| Nivel | Herramienta | Qué mide |
|---|---|---|
| Plataforma | Azure Monitor (métricas de la VM, gratuitas) | CPU, memoria disponible, red, disco |
| Alertas | `kcf-alerta-cpu-80` → grupo de acciones `kcf-ag-correo` | Correo si la CPU media pasa del 80 % durante 5 min (severidad 2) |
| Arranque | Diagnóstico de arranque gestionado | Captura de consola de la VM |
| Contenedores | `kcf-status` (opción 8) | Estado, salud, CPU y RAM por contenedor, RAM y disco de la VM |
| Aplicación | `/api/v1/store/health` | API y conexión a la base de datos |
| Negocio | `kcf-db-ver` | Pedidos, líneas y movimientos de stock en vivo |

Salida real (`metricas.txt` y `alertas.txt`):

```text
Percentage CPU           ultimo: 7.3 %        tendencia: [#_-=__=]
Available Memory Bytes   ultimo: 448 MB       tendencia: [-**###*]
Network In Total         ultimo: 373.4 KB     tendencia: [ __#___]
Network Out Total        ultimo: 530.7 KB     tendencia: [ *=##==]

Alerta             Activa    Severidad    Condicion       Umbral
kcf-alerta-cpu-80  True      2            Percentage CPU  80.0
```

En el portal: VM `kcf-expo-vm` → **Supervisión → Métricas** (gráficos) y **Alertas** (reglas y disparos).

## 10. Escalabilidad y elasticidad

![Escalabilidad y tolerancia a fallas](../diagrams/export/j-escalado-tolerancia.png)

- **Escalabilidad horizontal (probada):** `kcf-scale 3` crea 3 réplicas de la API y nginx reparte la carga entre ellas. Para medirlo se registró la CPU que consumió cada réplica durante 150 peticiones:

  ```text
  kaycare-pharmacy-backend-1     1348 ms de CPU
  kaycare-pharmacy-backend-2     1441 ms de CPU
  kaycare-pharmacy-backend-3     1218 ms de CPU
  ```

  El reparto es casi exacto en tercios. Cada réplica ocupa unos 55–67 MB de RAM.
- **Escalabilidad vertical (disponible):** la opción 5 de la app cambia el tamaño de la VM (`az vm resize`) a B2s (4 GiB) o B2ms (8 GiB). No se ejecutó para no gastar crédito; el comando está implementado.
- **Elasticidad (automática):**
  - **Hoy:** el apagado automático desasigna la VM cada noche (costo de cómputo 0) y se enciende bajo demanda.
  - **Diseño HA:** Container Apps escala de 3 a 10 réplicas según las peticiones HTTP concurrentes y vuelve a bajar solo; el frontend, de 2 a 6.
  - **Alternativa IaaS:** un *Virtual Machine Scale Set* con reglas de CPU detrás de un balanceador de carga (ver §13).

**Estado actual:** la API quedó con **2 réplicas** para la exposición.

## 11. Arquitectura de la nube

Arquitectura de **tres capas** desplegada sobre IaaS (diagrama H):
- **Presentación:** SPA Vue servida por nginx.
- **Lógica:** API REST Laravel sin estado, con servicios de dominio (catálogo, checkout, inventario, pedidos).
- **Datos:** PostgreSQL 16 con respaldo externo en Blob.

**Decisiones de arquitectura:**

| Decisión | Motivo |
|---|---|
| IaaS (VM) para la exposición | Costo casi cero con las horas gratuitas; control total |
| Mismo contenedor en IaaS y PaaS | Se migra a Container Apps sin reescribir código (Terraform listo) |
| Proxy inverso de mismo origen | Sin CORS, cookies `SameSite`, API sin puerto público |
| Identidad administrada | Ningún secreto para acceder a Azure |
| Respaldo fuera de la VM | Si se pierde la VM, los datos sobreviven en Blob |

La evolución diseñada a PaaS con alta disponibilidad (Container Apps con redundancia de zona y PostgreSQL Flexible ZoneRedundant) está en `docs/architecture/demo-vs-ha.md` y en el diagrama D.

## 12. Tolerancia a fallas

**Prueba real de inyección de fallos** (`kcf-chaos`): se mata el proceso de una réplica de la API (`kill -9`) y se mide cada segundo si la tienda responde.

| Escenario | Respuestas OK | Respuestas fallidas | Recuperación del contenedor |
|---|---|---|---|
| 3 réplicas | 6 de 6 | **0** | sano en 6 s (reinicios 0→1) |
| 1 réplica | 4 de 6 | **2** (HTTP 502 durante 2 s) | sano en 6 s (reinicios 0→1) |

Conclusión medida: **la redundancia elimina la caída**. Con varias réplicas, nginx reintenta en otra (`proxy_next_upstream`) mientras Docker reinicia la dañada.

| Fallo | Mecanismo | Estado |
|---|---|---|
| Caída de un proceso o contenedor | `restart: unless-stopped` + healthcheck | Probado (6 s) |
| Caída de una réplica | Varias réplicas + reintento de nginx | Probado (0 errores) |
| Corrupción o borrado de datos | Respaldo diario en Blob + restauración verificada | Probado |
| Apagado y encendido de la VM | Contenedores con reinicio automático; volúmenes persistentes | Probado: la VM se desasignó a las 23:59 del 6-dic y al encenderla el 7-dic la tienda volvió sola con todos sus pedidos |
| Pérdida de la VM | Disco administrado (LRS, 3 copias), snapshot incremental (opción 15), recreación con `cloud-init` + último respaldo | Diseñado |
| Caída de una zona o región | Diseño HA: zonas de disponibilidad, PostgreSQL ZoneRedundant, copias geo-redundantes | Diseñado |

**Punto único de fallo aceptado:** PostgreSQL es una sola instancia dentro de la VM. Mitigación: respaldo diario fuera de la VM (RPO ≤ 24 h) y restauración en segundos con 21 pedidos. En HA se resuelve con PostgreSQL Flexible ZoneRedundant.

## 13. Diseño de soluciones para la gestión de centros de datos empresariales

Escenario: una cadena de farmacias con su propio centro de datos (CPD) en Lima que da servicio a la tienda online y a los puntos de venta de sus locales.

![Centro de datos físico e híbrido](../diagrams/export/i-centro-datos-fisico.png)

| Área | Diseño | Objetivo |
|---|---|---|
| Clasificación | Tier III (mantenimiento sin parada, 99,982 %) | Disponibilidad |
| Conectividad | 2 ISP por medios distintos, routers de borde redundantes con BGP | Sin punto único en el acceso |
| Seguridad perimetral | Par de firewalls de nueva generación activo-pasivo con IPS; DMZ en VLAN 10 | Segmentación |
| Balanceo | Par de balanceadores HA con terminación TLS | Escalado y tolerancia |
| Cómputo | Clúster de virtualización de 3 hosts con HA y migración en vivo (N+1) | Cada host puede caer sin parar servicios |
| Datos | Base primaria + réplica síncrona; SAN RAID 10 con snapshots cada hora | RPO ≈ 0 local |
| Respaldos | Regla 3-2-1: 3 copias, 2 medios, 1 fuera del sitio (cifrada, en Azure Blob) | Recuperación ante desastres |
| Energía | UPS N+1 (15 min) + grupo electrógeno (48 h) | Continuidad eléctrica |
| Climatización | Aire de precisión con pasillos frío y caliente | Eficiencia (PUE) |
| Seguridad física | Biometría, CCTV, detección y extinción de incendios | Acceso controlado |
| Operación | NOC 24/7 con monitoreo de métricas, logs y alertas | Detección temprana |
| Gestión | Inventario de activos (CMDB), gestión de cambios y capacidad, ITIL | Gobierno |

**Gestión del CPD aplicada a la nube:** la app `kcf-vm-manager.ps1`, las etiquetas de recursos, la alerta de CPU y el apagado programado son el equivalente en la nube de las tareas de un NOC: inventario, monitoreo, ciclo de vida y control de costos.

## 14. Diseño de solución física y en la nube (híbrida)

El mismo diagrama I muestra la solución híbrida:
- **Físico (on-premise):** el CPD atiende la operación diaria con latencia baja para los puntos de venta, conectados por VPN SD-WAN.
- **Nube (Azure):**
  - **Recuperación ante desastres:** VPN Gateway sitio a sitio (IPsec), VMs o contenedores en espera y réplica de la base de datos.
  - **Respaldos externos:** las copias del CPD se guardan cifradas en Blob Storage.
  - **Picos de demanda (cloud bursting):** la tienda online se escala en Azure, por ejemplo en campañas.

**Comparación físico vs. nube:**

| Criterio | Centro de datos físico | Nube (lo desplegado) |
|---|---|---|
| Inversión | CAPEX alto (servidores, UPS, clima) | OPEX por uso (la VM cuesta casi 0 con las horas gratuitas) |
| Tiempo de aprovisionamiento | Semanas | Minutos (`cloud-init`) |
| Escalado | Comprar hardware | `kcf-scale` / `az vm resize` |
| Tolerancia a fallas | Duplicar hardware | Zonas, réplicas, servicios gestionados |
| Control | Total | Compartido (modelo de responsabilidad compartida) |
| Cumplimiento y latencia local | Alto | Depende de la región |

**Recomendación del diseño:** un modelo **híbrido**. Lo sensible y de baja latencia (POS, inventario local) va en el CPD; la tienda online, los respaldos y la recuperación ante desastres van en Azure. Así la tienda escala con la demanda sin sobredimensionar el CPD.

---

## Guion de demostración en vivo (5 minutos)

1. **Tienda:** abrir <http://kaycare-farmacia.northcentralus.cloudapp.azure.com> y hacer un pedido simulado.
2. **Base de datos:** opción 14 de la app, o en el portal: VM → Ejecutar comando → `kcf-db-ver`. Aparece el pedido y el descuento de stock.
3. **Gerenciamiento:** opción 1 (estado) y opción 6 (métricas).
4. **Escalado:** opción 9 con 3 réplicas; se muestra el reparto de CPU entre réplicas.
5. **Tolerancia a fallas:** opción 10. Se mata una réplica y la tienda sigue respondiendo.
6. **Almacenamiento:** opción 11 (respaldar) y opción 12 (listar en Blob). En el portal: cuenta `kcfexpo17736` → Contenedores → `respaldos-bd`.
7. **Monitoreo:** en el portal, VM → Alertas: regla `kcf-alerta-cpu-80`.

Cada acción dentro de la VM tarda entre 20 y 40 s, porque Run Command viaja por Azure Resource Manager y no abre puertos.

## Costo (crédito de estudiante)

| Recurso | Costo estimado |
|---|---|
| VM `B2ats_v2` | US$ 0 dentro de las 750 h/mes de la oferta (comprobado en la factura de MOVA con el mismo tamaño) |
| Disco P6 64 GB | incluido en los 2 discos P6 gratuitos de la oferta |
| IP pública Standard | ≈ US$ 0,005/h (≈ US$ 3,6/mes si se deja encendida) |
| Storage (respaldos de ~12 KB, 7 días) | < US$ 0,01/mes |
| Alerta de métrica | ≈ US$ 0,10/mes |
| Grupo de acciones (correo) | gratis hasta 1000 correos/mes |

**Para borrar todo** al terminar (irreversible):

```bash
docker run --rm -v kcf-azure-cli:/root/.azure mcr.microsoft.com/azure-cli:2.91.0 az group delete -n kaycare-farmacia-expo-rg --yes --no-wait
```

## Limitaciones declaradas

- La tienda usa **HTTP**, no HTTPS. Para HTTPS haría falta un certificado (Let's Encrypt con un proxy) o el ingress de Container Apps del diseño HA.
- PostgreSQL es una sola instancia (§12).
- El escalado vertical, el snapshot y el autoscale de HA están implementados o diseñados, pero no se ejecutaron para no gastar crédito.
- El centro de datos físico (§13–14) es un **diseño**: no existe infraestructura física.
- El repositorio es privado: la VM no puede descargar cambios nuevos por sí sola. Se actualiza con la opción 16 de la app.
