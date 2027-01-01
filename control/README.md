# cnm-control

Configuración declarativa de CNM: se describe **cómo debe quedar** y la herramienta
calcula la diferencia con la base de datos `onm`, la enseña (`plan`) y la aplica
(`apply`). El diseño, las decisiones y el plan de trabajo están en `cnm-docs`,
`70-Proyectos/cnm-control/PROY-CNM-cnm-control-Diseno`. El estilo del código sigue
`REF-CNM-Estilo-Scripts`: nombres y comentarios en inglés; ayuda y mensajes en
español, sin tildes.

**Estado:** tipos de recurso (`kind`) `view` (alta, padre, usuarios), `device` (alta y modificación,
SNMP v1, v2 y v3), `monitor` (alta y cambio de monitores SNMP y xagent), `metric-def` (métricas de latencia configuradas desde una base y copias de xagent), `alert-response` (avisos de la respuesta a alertas: correo y aplicaciones) y `metric` (latencia, SNMP
con y sin instancias, y xagent sin instancias: provisión, monitor, `c_label` y asociación a
vistas estáticas). Auditoría en `qactions`. `export` y `new profile` copian un dispositivo. Plan guardado (`plan --save`, `apply --plan ID`). Cola de `actionsd` (`apply`, `--wait`, `status`; `--sync`). Sin borrados.

## Estructura

```
/opt/cnm/control/
  bin/cnm-control                   orden de línea de órdenes
  lib/CNMControl/Core.pm            registro de tipos de recurso, validación, plan y aplicación
  lib/CNMControl/Profile.pm         perfil + inventario  =>  estado deseado
  lib/CNMControl/Kind/*.pm          un módulo por tipo de recurso (View, Device, MetricDef, Monitor, Metric,
                                    AlertResponse)
  lib/CNMControl/Instances.pm       instancias SNMP: texto, clave y selectores
  lib/CNMControl/Export.pm          un dispositivo como estado (export) o como perfil
  lib/CNMControl/Engine.pm          trabajo del motor compartido (workset, leer instancias)
  lib/CNMControl/SavedPlan.pm       planes guardados: huellas, caducidad, guardar, leer y borrar
  lib/CNMControl/Queue.pm           la cola: trabajos, resultados, fila de qactions, espera
  rules/instance-keys.json          reglas de identidad de las instancias, por subtipo
  profiles/                         perfiles del producto (los de la instalación van en
                                    /cfg/cnm-control/profiles; con el mismo nombre, manda ese)
  profiles/examples/                ejemplos para copiar a /cfg/cnm-control/profiles y adaptar
  t/CTL_*.t                         pruebas sin base de datos
```

Cada tipo de recurso implementa `order`, `validate`, `key`, `read`, `diff` y `apply` (ver la
cabecera de `Core.pm`). Añadir un tipo de recurso es un módulo y una línea en `%KINDS`.
En el estado, cada recurso dice su tipo en `kind` (no `class`: en CNM «clase» ya
significa otras cosas, como `alert_type.class`, y `class` es palabra reservada en PHP,
JavaScript y Python).

## Formato

Todo en **UTF-8**: los ficheros que lee (los que no lo están se rechazan, con la línea), los
que escribe (`export`, `new profile`, la cola, los planes guardados) y la pantalla. Los de la
cola y los planes guardados escritos antes de 0053 (en Latin-1) se siguen leyendo. El
`engine.log` de cada ejecución, como lo escribe el motor.

Las claves de los ficheros y los tipos de recurso van en inglés, como en
`CNM-METRICS`:

```json
{ "version": 1,
  "resources": [
    { "kind": "view",   "name": "Tiendas" },
    { "kind": "device", "name": "tda-01", "domain": "local", "ip": "10.20.1.10" },
    { "kind": "metric", "device": "tda-01.local", "subtype": "disp_icmp",
      "c_label": "Disponibilidad tda-01", "views": ["Tiendas"] } ] }
```

Un perfil añade `parameters` (`required`, `default`, `descr`) y usa `{param}` en
los recursos; ver `profiles/examples/icmp-basic.json`. `cnm-control list profiles` dice
qué perfiles hay y de dónde sale cada uno.

El inventario es un CSV con `;`. La primera línea tiene los nombres de los
parámetros del perfil, en cualquier orden. Una columna `custom.<campo>` lleva el
valor del campo de usuario `<campo>` (`cnm-control list fields`) para el
dispositivo de esa fila: sin distinguir mayúsculas, en cualquier orden. Una
celda vacía no toca el campo, y el valor del inventario gana al que ponga el
perfil.

Los atributos del dispositivo (`domain`, `type`, `critic`, `status`, `geodata`,
`version`, `community`, `org_profiles`) pueden ir como columna aunque el perfil no los declare, con
su nombre o como `device.<atributo>`; una celda vacía no los toca. Si el perfil
tiene un parámetro con ese nombre que significa otra cosa, la columna sin prefijo
es el parámetro y `device.<atributo>` es el atributo.

`org_profiles` son los perfiles organizativos, separados por `|`, y se **añaden**: un
dispositivo nuevo queda en `Global` y en esos, y a uno que ya existe se le añaden los que
le falten sin quitarle ninguno. Los nombres tienen que existir.

`--set columna=valor` rellena esa columna en las filas que la dejan vacía, esté o no
en el CSV. Manda la celda, luego `--set` y luego el valor por defecto del perfil.

El dominio por defecto del perfil solo se usa al crear: si la IP ya existe con ese
nombre en otro dominio, el equipo conserva el suyo. Un dominio escrito en el CSV o
con `--set` se comprueba entero, como el nombre.

Una columna `c_label.<subtipo>` lleva el título de la métrica `<subtipo>` de esa
fila (`c_label.disp_icmp`, `c_label.mon_icmp`), y puede usar los parámetros de la
fila: `{name} - ICMP Availability`. Con `--set c_label.disp_icmp=...` vale para todo
el lote. La fila tiene que tener exactamente una métrica de ese subtipo. El título
que pone el perfil es un valor por defecto: solo se escribe en una métrica nueva o
sin título, y nunca sustituye a uno que ya tenga (por ejemplo, cambiado en la
consola); la columna y `--set` lo cambian siempre.

```
name;ip;view;custom.Proveedor;c_label.mon_icmp
tda-01;10.20.1.10;Tiendas;ACME;Servicio ICMP enlace 4G
tda-02;10.20.1.11;Tiendas;;
```

## Uso

```
cnm-control list views --search tienda
cnm-control plan  --profile icmp-basic --inventory tiendas.csv
cnm-control plan  --profile icmp-basic --inventory sede.csv --set view="ALCALA" --set critic=75
cnm-control plan  --profile device-update --inventory mant.csv --set status=2
cnm-control plan  --profile device-update --inventory renombrar.csv
cnm-control apply --profile icmp-basic --inventory tiendas.csv --confirm
cnm-control expand --profile icmp-basic --inventory tiendas.csv > estado.json
cnm-control plan  -f estado.json --json
cnm-control plan  --profile icmp-basic --inventory tiendas.csv --save
cnm-control list  plans
cnm-control apply --profile icmp-basic --inventory tiendas.csv --plan 20261201-195600-a1b2c3 --confirm
cnm-control apply --profile icmp-basic --inventory tiendas.csv --confirm --wait
cnm-control status 20261202-150000-a1b2c3
cnm-control apply --profile icmp-basic --inventory tiendas.csv --confirm --sync
```

**Plan guardado** (`cnm-docs`, `PROY-CNM-cnm-control-Diseno` §5.1). `plan --save` guarda el
plan en `/store/data/support/cnm-control/state/plans/<id>.json` (carpeta 0700, fichero
0600) y da su identificador. `apply --plan ID`, con la misma ENTRADA, solo lo aplica si es
del mismo equipo, `cid` y versión de `cnm-control`, no ha caducado (24 horas, o
`--max-age HORAS` al guardarlo), la ENTRADA es la misma y el plan calculado otra vez es
igual al guardado. Un plan se borra al empezar a aplicarlo y, caducado, al empezar
cualquier `plan` o `apply`. La comunidad SNMP no se guarda en ninguna forma.

**Cola** (`PROY-CNM-cnm-control-Diseno` §5.2). `apply --confirm` calcula y muestra el plan y, si
hay cambios, lo deja en la cola de `actionsd`: una fila en `qactions` (`task` `cnm-control`,
`atype` 24, la de la auditoría) y una copia de la ENTRADA en
`/store/data/support/cnm-control/state/queue/<id>.json` (0600, con la comunidad mientras espera;
se borra al empezar a aplicarlo). Escribe `ENCOLADA <id>` y vuelve. `actionsd` lo aplica en su
siguiente vuelta con la acción interna `cnm-control` (`cnm-control run-job <id>`), uno detrás de
otro; la salida y el resultado quedan en `state/queue/<id>.out` y `.result` 24 horas.
`--wait [--wait-max SEG]` espera (3600 s por defecto) y termina con su resultado, o con 3 si no ha
terminado; `status <id>` lo consulta después. `--sync` aplica en este proceso, como antes. Para
encolar, el motor tiene que tener la acción interna `cnm-control`; si no, `apply` falla y pide
`--sync`.

A un dispositivo creado en el `apply` se le calcula el asistente (aplicaciones y
métricas disponibles) al darlo de alta; sus métricas se crean después, comprobadas contra
ese asistente. Con `--no-assistant` el alta es más rápida, sin asistente, y entonces no
se le pueden pedir métricas SNMP. A uno que ya existía no se le recalcula, salvo que
cambie su nombre, su dominio o su IP.

Para cambiar el nombre, el dominio o la IP de un dispositivo, el inventario lleva el valor
actual en `name_from`, `domain_from` o `ip_from` (en `-f`, `"from": {...}`). Un cambio
por fila: el nombre y el dominio (el equipo se busca por su IP) o la IP (se busca por su
nombre):

```
name;ip;name_from
sede-10;10.1.1.10;sede-01

name;ip;ip_from
sede-10;10.1.1.50;10.1.1.10
```

Hace lo mismo que la ficha del dispositivo en la consola: cambia el sufijo
` (nombre.dominio)` de las etiquetas de sus métricas o, con la IP, sus alertas remotas y
sus tareas; regenera los datos de los crawlers y pregunta por MIB-2 si cambia la IP; pide
la recarga del gestor de traps; recalcula el asistente y las aplicaciones, en primer
plano; y rehace la ficha. Los títulos (`c_label`) con el nombre o la IP anteriores no se
cambian: el plan los lista.

Las métricas **SNMP** (`cfg` 1 y 3 de `cfg_monitor_snmp`, y las `cfg` 2 con `esp` TABLE,
que son una sola métrica) solo se crean si están en el asistente del dispositivo: si no están, si el
dispositivo no tiene asistente o no tiene SNMP, es un error en el `plan`; para un
dispositivo nuevo, se comprueba en el `apply` contra el asistente recién calculado, y la
que no esté no se crea (error) y el resto sigue. Aun así, el motor pregunta al equipo al
crearla y no la crea si no responde a su OID: el `apply` lo dice.

Las métricas **SNMP con instancias** (`cfg` 2: discos, interfaces...) llevan un selector
en `instances`, que dice qué instancias se quieren, no cuáles tiene otro equipo:

```
{ "kind": "metric", "device": "srv-01.local", "subtype": "disk_mibhost",
  "instances": { "key": ["C:", "/var"] }, "watch": "s_disk_mibhost-161ae2d5", "views": ["Servidores"] }
```

- `{"key": [...]}`: por su clave. La clave es el texto de la instancia (la etiqueta sin la
  descripción del subtipo ni el ` (equipo)` del final); en `disk_mibhost`, la unidad de un
  disco Windows (`C:` de `C:\ Label:OS`). Las reglas están en `rules/instance-keys.json`.
  Un subtipo sin regla usa el texto entero, y el plan avisa.
- `{"all": true}`, `{"label_like": "..."}` (expresión regular sobre la etiqueta entera) o
  `{"iid": [...]}` (índices literales: solo en el mismo equipo).
- Una clave, un `iid` o una expresión sin ninguna instancia es un error; con
  `"missing": "warn"`, un aviso. Una clave que corresponde a varias instancias (dos
  interfaces con el mismo nombre) es siempre un error: se afina con `label_like` o `iid`.
- **Solo añade**: activa las elegidas y no desactiva ninguna. Con `"exact": true`, deja
  activas solo las elegidas y **borra las métricas de las demás** (abajo, «Borrar métricas»).
- Las instancias salen de la plantilla del equipo; si no tiene ese subtipo en la plantilla,
  el plan se las pregunta al equipo, sin escribir nada. Las de un equipo que se da de alta
  en el mismo estado se buscan en el `apply`, después del alta.
- Se activan como la pestaña «Dispositivos» de una métrica en la consola: fila de la
  plantilla activa (con su monitor) y provisión en modo 0. Esa provisión revisa toda la
  plantilla del equipo y borra sus métricas en azul: el plan lo avisa.
- **Títulos** (`c_label`): cada instancia es una métrica con su propio título.
  `{instance}` se sustituye, en el plan, por la clave de cada instancia
  (`"Disco {instance} de {name}"` → `Disco C: de tda-50`). Un título sin `{instance}`
  para más de una instancia es un error: todas tendrían el mismo. En un perfil,
  `{instance}` no es un parámetro: no se declara y se queda en el título hasta el plan.

Las métricas de **latencia** se crean aunque el equipo no las ofrezca, con un aviso: un
equipo que no responde a ping es justo lo que mide `disp_icmp`.

El **monitor** de una métrica (`watch`, o la columna `watch.<subtipo>`) tiene que existir
y ser de ese subtipo; se crea antes, en la consola. `-` en la columna (o `null` en `-f`)
quita el monitor. Al cambiarlo se regeneran los datos de los crawlers de ese
dispositivo, como hace la consola.

Cada `apply` deja el plan, la salida del motor y el resultado en
`/store/data/support/cnm-control/runs/AAAAMMDD-HHMMSS-apply/`, y el bloqueo en
`/store/data/support/cnm-control/state/`. Al terminar vuelve a calcular el plan: si no
sale vacío, termina con error.

Cada `apply` que ejecuta acciones deja además una fila en `qactions` con `atype` 24
(`ATYPE_CNM_CONTROL`): se ve en la auditoría de la consola con la fecha, el resumen de las
acciones, el usuario del sistema, el resultado y el directorio de la ejecución.

Si el plan tiene errores, la salida empieza por `NO SE PUEDE APLICAR`, enseña las
causas, agrupa los errores que solo repiten otro (`--verbose` los lista) y marca las
acciones como bloqueadas: `apply` no aplica ninguna mientras haya un error.

Código de salida: 0 bien; 1 error en el plan, al aplicar o al comprobar; 2 uso
incorrecto.

## Borrar una vista (`absent`)

```json
{ "version": 1, "resources": [ { "kind": "view", "name": "Sede Vieja", "state": "absent" } ] }
```

Por su nombre (único en su `cid`; `list views` lo da). Borra como la consola
(`custom_pro` `onm/inc/Store.php` `delete_views`): la vista, sus filas de métricas, sus
enlaces con su padre y con sus subvistas y sus usuarios; y lo que la consola deja: sus
alertas remotas, los elementos de su panel y las cachés de búsqueda. **Las métricas y los
usuarios se quedan.** Sus **subvistas se quedan sin ese padre**, como en la consola, y el
plan lo avisa nombrándolas; las subvistas de su padre se vuelven a contar. Una vista con
reglas es un error. Una que no existe no es un cambio. Borrarla y usarla en el mismo estado
(como padre, o en `views` de una métrica) son dos pasos. Tope: 5 vistas por `apply`.

Restaurar: `mysql onm < db.sql` (comprueba antes que su id y su nombre están libres y que
siguen su padre, sus subvistas, sus usuarios y sus métricas). `state.json` la crea de nuevo,
con otro id, su padre y sus usuarios; sin sus métricas ni sus subvistas.

## Borrar un equipo (`absent`)

```json
{ "version": 1, "resources": [
  { "kind": "device", "ip": "10.1.1.10", "name": "sede-01", "domain": "local", "state": "absent" } ] }
```

La IP, el nombre y el dominio tienen que ser los del equipo; uno que no existe no es un
cambio (si su nombre es de otra IP, el plan lo avisa). Borra como la consola (`custom_pro`
`onm/inc/Store.php` `delete_device`): sus métricas, como `absent` de métricas (con sus RRD
copiados), su fila, sus campos de usuario, sus perfiles organizativos, su ficha, sus alertas
abiertas y su histórico, sus filas en los avisos, su plantilla, su asistente y sus
aplicaciones, sus tickets; y lo que la consola deja: sus alertas remotas y sus tareas (por
su IP), sus credenciales, sus tipos de aplicación, sus alertas remotas en vistas y sus filas
de trabajo de los crawlers (después, `workset -f`); y pide la recarga del gestor de traps.
**No toca su histórico** (eventos, notificaciones, logs). Un equipo con filas en tablas que
no se saben borrar (las vacías en producción: `cfg_devices2items`, `devices_ip`, `assets`…),
con métricas que `cnm-watch` está borrando o de un tipo que no se sabe borrar, es un error.

Un estado que borra un equipo **solo lleva ese borrado**: lo demás, en otro `apply`. Tope: 1
equipo por `apply`; sus métricas cuentan para el tope de `metric` (un equipo con más de 50
necesita `--max-delete`).

Restaurar: `mysql onm < db.sql`, cuando `cnm-watch` haya quitado sus métricas (unas 50 por
minuto; hasta entonces para con «alguna metrica sigue en metrics»); comprueba antes que su
id, su IP y su nombre están libres. Después, `sh restaurar-rrd.sh`, `workset` del equipo y
la recarga de traps (`LEEME.txt` da las órdenes). **`db.sql` lleva la fila del equipo entera,
con sus credenciales** (community SNMP, WBEM): la copia es solo para root. `state.json` es su
`export`: lo crea de nuevo, con otro id y sin histórico (SNMP v1/v2 no va: la community no se
escribe nunca).

## Borrar métricas de un equipo (`absent`, y `exact` en las instancias)

`"state": "absent"` borra la métrica de un equipo. En un subtipo con instancias hace falta
un selector, que dice cuáles se borran (`{"all": true}` para todas); `"instances": {...,
"exact": true}` hace lo contrario: deja las que elige y borra las demás.

```json
{ "version": 1, "resources": [
  { "kind": "metric", "device": "srv-01.local", "subtype": "mib2_uptime", "state": "absent" },
  { "kind": "metric", "device": "sw-01.local", "subtype": "traffic_mibii_if", "state": "absent",
    "instances": { "key": ["Gi0/1", "Gi0/2"] } },
  { "kind": "metric", "device": "sw-02.local", "subtype": "status_mibii_if",
    "instances": { "label_like": "^(Te|TenGigabitEthernet|xe-)", "exact": true } } ] }
```

Borra como la consola (`custom_pro` `onm/inc/Store.php` `delete_metrics`), con lo mismo que
`unused` (sus RRD copiados y comprimidos, sus alertas, su histórico, sus vistas y sus filas
en los avisos), y deja su fila de plantilla inactiva (`status=1`): el motor no la vuelve a
crear. En SNMP borra también `metric2snmp`, sus filas de trabajo y la alerta `mon_snmp` del
equipo. Una métrica activa sin fila en la plantilla se trata como una instancia más, con el
`iid` y la etiqueta de la métrica, y el plan lo dice. Una clave que ya no está, o una métrica
que ya no existe, no es un cambio.

- `exact` que no elige ninguna instancia es un error: las borraría todas. Para eso,
  `absent` con `{"all": true}`.
- Borrar una instancia y pedirla en otro recurso del mismo estado son dos pasos.
- En el mismo `apply`, primero se borra y después se activan las elegidas.
- Cada métrica cuenta para el tope de `metric` (50): un `exact` en un equipo de 250
  interfaces necesita `--max-delete`.
- `exact`, como `absent`, solo desde un fichero con `-f`, nunca desde un perfil o un
  inventario.

Restaurar: igual que `unused` (`db.sql` después de que `cnm-watch` quite las filas,
`restaurar-rrd.sh` y el workset de `LEEME.txt`). `db.sql` vuelve a activar su fila de
plantilla. **La community no se escribe en la copia**: `db.sql` la toma del equipo (con
SNMPv3, la columna guarda el id del perfil y se copia tal cual); una métrica cuya fila de
`metric2snmp` no es la de su equipo no se borra. `state.json` la crea de nuevo, con sus
instancias por su clave.

## Monitores

Un monitor de un subtipo (SNMP `cfg` 1, 2 o 3; xagent `cfg=1` con `iptab=1`) se identifica
por el subtipo y su causa, sin distinguir mayúsculas; si ninguno del subtipo tiene esa
causa, por sus condiciones (comparadas en forma canónica: `=` y `==`, `<>` y `!=`, `and` y
`&&`, `or` y `||` son lo mismo), y entonces se le cambia la causa. Así se cambia un umbral
manteniendo la causa, o la causa manteniendo los umbrales. Si no hay ninguno se crea, con el
identificador `s_<subtipo>-<md5(causa)[0:8]>`; si existe, se cambian sus condiciones y su
ventana. Con `"monitor": "s_..."` se apunta a uno concreto, para cambiarle la causa. El `watch` de una métrica admite el identificador o la causa, también la de
un monitor del mismo estado:

```json
{ "version": 1, "resources": [
  { "kind": "monitor", "subtype": "xagt_004018", "cause": "DNS lento",
    "expr": { "red": "v1>3", "orange": "v1>1" }, "window": 0 },
  { "kind": "metric", "device": "srv-01.local", "subtype": "xagt_004018", "watch": "DNS lento" } ] }
```

Las expresiones admiten solo `v1` a `v25`, números, `+ - * /`, comparaciones (`< <= > >= = ==
!= <>`), `and`, `or`, `&&`, `||` y paréntesis: el motor las evalúa con `eval` de Perl
(4.155 en `REG-CNM-Seguridad`). Se escriben como la consola: las condiciones por posición en
`alert_type.expr`, la severidad más grave, `class` y `apptype` del subtipo, y su documentación
en `tips`. `custom=0` es de la métrica (el subtipo, de base o de un plugin), no del monitor:
los monitores los crea casi siempre el usuario (los pocos de base son didácticos) y se cambian
o se borran igual vengan de donde vengan.

Borrar un monitor: su identificador (`cnm-control list monitors`, con `--search` por la causa
o `--device`) y su causa, que tienen que coincidir:

```json
{ "version": 1, "resources": [
  { "kind": "monitor", "monitor": "s_disk_mibhost-489a770c", "cause": "DISCO UMBRAL50", "state": "absent" } ] }
```

Hace lo que la consola: lo quita de sus métricas y de las filas de sus plantillas
(`watch='0'`), borra sus alertas abiertas (sin pasar al histórico), su documentación y sus
avisos (con sus dispositivos, transportes, aplicaciones e histórico de envíos), y el
monitor; después, workset de sus dispositivos. Sus avisos son los que lo tienen en `monitor`
y su `id_alert_type` (el motor une aviso y alerta por `id_alert_type`, la consola enseña
`monitor`): si en alguno no coinciden, error y no se borra nada. El plan dice todo eso con
cuentas y los avisos por id y nombre. Un estado que borra un monitor no puede usarlo en otro
recurso (el `watch` de una métrica, otro monitor o un aviso): son dos pasos. Tope: 10 por
apply.

La copia: `db.sql` devuelve el monitor, su documentación y sus avisos con sus ids, y el
monitor a sus métricas y plantillas. Antes de escribir nada comprueba que el monitor y sus
avisos no existen ya y que sus métricas y filas de plantilla siguen ahí sin monitor; si no,
para (`ERROR 1644 ... cnm-control: ...`) y no escribe nada. Sus alertas abiertas van aparte,
en `alertas.sql`, solo como registro: no se aplica (con el monitor de vuelta, si la condición
se cumple, el motor abre alertas nuevas). Después de `db.sql`, el workset que dice
`LEEME.txt`.

## Métricas propias: latencia configurada

Una métrica de latencia configurada desde una base (`cfg_monitor` con `cfg=0`, menos
`mon_snmp` y `mon_xagent`) se identifica por su descripción; si ninguna la tiene, por sus
parámetros, y entonces se le cambia la descripción. Se crea como la consola, con el
identificador `w_<base>-<md5(params)[1:9]>`. Cambiar sus parámetros vuelve a provisionar las
métricas de los dispositivos que la usan. Los parámetros secretos (los que acaban en `pwd`)
tienen que ir vacíos: la latencia los guarda como texto. Una métrica de un dispositivo puede
nombrarla por su descripción, también en el mismo estado:

```json
{ "version": 1, "resources": [
  { "kind": "metric-def", "type": "latency", "from": "mon_tcp", "description": "TCP 8080 app",
    "params": { "port": "8080" } },
  { "kind": "metric", "device": "srv-01.local", "subtype": "TCP 8080 app" } ] }
```

## Métricas propias: copia de xagent

Una copia de un subtipo xagent con `cfg=1`, con sus parámetros. Cada parámetro se nombra por su
prefijo, distinguiendo mayúsculas (`-p` y `-P` son dos); uno sin prefijo, por su descripción.
Un texto activa el parámetro con ese valor; `true`, sin valor; los que no se dan no se usan, salvo
la IP del dispositivo (tipo 2), que se usa siempre y la pone el motor. Un secreto (tipo 1) solo
admite una variable `$sec.<tipo>.user|pwd`. Se identifica por su descripción o, si ninguna copia
del mismo script la tiene, por sus parámetros; la nueva es `custom_<md5(origen + parámetros)[0:8]>`.
Los monitores del origen no se copian: se declaran. Cambiar sus parámetros regenera los datos de
los crawlers de los dispositivos que la usan:

```json
{ "version": 1, "resources": [
  { "kind": "metric-def", "type": "xagent", "from": "xagt_004xxx", "description": "vCenter rendimiento",
    "params": { "-u": "$sec.vmware.user", "-p": "$sec.vmware.pwd", "-P": "443", "-H": "esx01" } },
  { "kind": "monitor", "subtype": "vCenter rendimiento", "cause": "Latencia alta", "expr": { "red": "v1>100" } },
  { "kind": "metric", "device": "vc01.local", "subtype": "vCenter rendimiento", "watch": "Latencia alta" } ] }
```

## Métricas propias: retirarlas de todos los equipos (`unused`) o borrarlas (`absent`)

`"state": "unused"` retira una métrica propia (latencia o xagent, `custom=1`) de todos los
equipos y conserva la definición, sus monitores y sus avisos, para aplicarla más adelante. Se
nombra por su tipo, su identificador (`cnm-control list metric-defs`) y su descripción, que
tienen que ser de la misma:

```json
{ "version": 1, "resources": [
  { "kind": "metric-def", "type": "xagent", "subtype": "custom_7c1d4886", "description": "Number of Files in share asw/buffer", "state": "unused" } ] }
```

Borra sus métricas como la consola: las marca con `status=3` (las quita `cnm-watch`), las saca
de sus vistas (y recuenta las vistas), borra sus alertas abiertas, su histórico de alertas,
`alerts_read`, `metric2agent`/`metric2latency`, sus filas en las tablas de trabajo de los
crawlers y en los avisos, y su RRD; y las filas de su subtipo en las plantillas de los equipos.
Después, workset de sus equipos. Sus métricas cuentan para el tope de `metric` (50): una
definición en 200 equipos necesita `--max-delete`. El RRD se aparta (`.removed-…`), se copia
comprimido en `backup/rrd/`, se comprueba la copia y se borra; si algo falla antes de escribir
en la base, vuelve a su nombre y no se borra nada. Un estado que la retira no puede usarla en
otro recurso (una métrica, cambiar la definición, los equipos de un aviso): son dos pasos.

Restaurar: `mysql onm < db.sql` (comprueba antes que la definición, sus vistas y sus avisos
siguen, que sus métricas ya no están, también que `cnm-watch` ya las ha quitado, y que no
vuelve a estar en ninguna plantilla), después `sh restaurar-rrd.sh` de la copia, que
descomprime cada RRD en su sitio con el dueño y los permisos que tenía, sin pisar ninguno
(`EXISTE …` y código 1 si alguno ya está), y el workset que dice `LEEME.txt`. Las alertas
abiertas no vuelven (`alertas.sql` es solo un registro). `state.json` las crea de nuevo, con
otro id y RRD nuevo.

`"state": "absent"` hace lo mismo y además **borra la definición**: sus parámetros, su
documentación, sus monitores (los de `alert_type` con `mname` = su identificador, como el
borrado de un monitor) y sus avisos, los suyos (`monitor` = su identificador, en las de
latencia) y los de sus monitores, con sus equipos, transportes, aplicaciones y avisos
enviados. Una del producto (`custom=0`) nunca se toca. Cuentan para sus topes: sus métricas
para `metric` (50), sus monitores para `monitor` (10) y sus avisos para `alert-response` (10).

```json
{ "version": 1, "resources": [
  { "kind": "metric-def", "type": "latency", "subtype": "w_mon_tcp-1a2b3c4d", "description": "TCP 8080", "state": "absent" } ] }
```

Un estado que la borra no puede usarla, ni a sus monitores ni sus avisos, en otro recurso: son
dos pasos. Si además pide borrar uno de sus monitores o avisos, no hace nada con ese recurso
y lo dice. Una que ya no existe no es un cambio.

Restaurar es igual (`db.sql`, que comprueba además que la definición, sus monitores y sus
avisos no existen, y `restaurar-rrd.sh`). `state.json` vuelve a crear una de **latencia**
(base, parámetros sin secretos, severidad y grupo, y sus métricas); una **xagent** no, porque
su fila no dice de qué subtipo salió: solo se restaura con `db.sql`.

## Avisos: respuesta a alertas

Un aviso de la rama «Respuesta a alertas» de la consola: un correo y/o una aplicación cuando un
monitor pone (y, si se pide, quita) una alerta en sus dispositivos. **Se cambia por su `id`**, que
la consola no enseña y cnm-control sí:

```
bin/cnm-control list alert-responses --device srv-01.local      # tambien --search, --monitor, --transport
bin/cnm-control export --alert-response 1332 -o /tmp/aviso.json   # el aviso entero, con su id
bin/cnm-control list transports                                   # por nombre; nunca su destino
```

Con `id` se puede cambiar todo, también el monitor y el nombre, como en la consola; un `id` que
no existe es un error, nunca un alta. Sin `id` es uno nuevo: si ya hay uno con ese monitor y ese
nombre, es el mismo si no difiere en nada (aplicar dos veces no duplica) y un error que da su
`id` si difiere. Nada se adivina.

```json
{ "version": 1, "resources": [
  { "kind": "monitor", "subtype": "xagt_004018", "cause": "DNS lento", "expr": { "red": "v1>3" } },
  { "kind": "metric", "device": "srv-01.local", "subtype": "xagt_004018", "watch": "DNS lento" },
  { "kind": "alert-response", "name": "DNS lento - NOC", "monitor": "DNS lento",
    "transports": ["NOC"], "devices": ["srv-01.local"], "notify_on_clear": true, "window": 300 } ] }
```

- `monitor`: identificador o causa de un monitor (también del mismo estado; con `subtype` si la
  causa está en varios subtipos), una métrica de latencia por identificador o descripción, o
  `mon_icmp`, `disp_icmp`, `mon_snmp`. Las alertas remotas, más adelante.
- `severity` (`red`, `orange`, `yellow`): solo en un monitor de varias severidades, y entonces
  obligatoria; los demás heredan la suya.
- `transports`: solo de correo, por su nombre. `transports` y `apps` son la lista entera.
- `devices`: se añaden y nunca se quitan. Uno vale si tiene una métrica activa con ese monitor,
  en la base o en el mismo estado; se escribe una fila por instancia, como la consola (`ALL` en
  `mon_snmp`). Uno que ya tiene alguna fila del aviso no se toca.
- `notify_on_clear`, `app_on_clear`, `app_immediate`, `multi_severity_once`, `window`,
  `template`, `title_template`: al crear, lo que no se da queda sin marcar, con ventana 0 y
  plantillas vacías; al cambiar, no se toca.

No se borra ningún aviso. El motor solo mira el dispositivo, no la instancia
(`Store.pm:6870-6872`): pendiente de medir (I1).

## Parámetros de la configuración (`setting`)

Un parámetro de una **lista cerrada** (`cnm-control list settings`), donde lo guarda la consola:

- en `cnm_config`: LDAP (`ldap_host`, `ldap_port`, `ldap_ssl`, `ldap_connection_name`,
  `ldap_connection_passwd`, `ldap_base_dn`, `ldap_search_param`) y la retención
  (`max_days_event`, `max_number_event`, `max_days_alerts_store`, `max_number_alerts_store`,
  `max_days_audit`, `max_number_audit`). La fila tiene que existir: la consola solo la cambia;
- en `/cfg/onm.conf`: el correo (`NOTIF_MX`, `NOTIF_MX_PORT`, `NOTIF_MX_TLS`, `NOTIF_MX_AUTH`,
  `NOTIF_MX_AUTH_USER`, `NOTIF_MX_AUTH_PWD`, `NOTIF_FROM`, `NOTIF_FROM_NAME`, `NOTIF_SUBJECT`) y
  `WWW_SERVER_URL`. Se cambian todas las líneas de la clave que no empiezan por `#` (el motor lee
  la última); una que no está, se añade al final. El fichero se sustituye de una vez, con su
  dueño, su grupo y su modo. `notificationsd` lo vuelve a leer solo cuando cambia.

```json
{ "version": 1, "resources": [
  { "kind": "setting", "name": "NOTIF_MX", "value": "smtp.example.com" },
  { "kind": "setting", "name": "NOTIF_MX_AUTH_PWD", "value_file": "/root/cnm/smtp.pwd" } ] }
```

- **Los secretos** (`ldap_connection_passwd`, `NOTIF_MX_AUTH_PWD`) van siempre en `value_file`:
  un fichero normal del usuario que ejecuta `cnm-control`, en modo 600, de hasta 4096 bytes; su
  primera línea es el valor. El plan, los planes guardados y el directorio de la ejecución
  llevan la ruta, nunca el valor: el plan solo dice «cambia». El apply vuelve a leer el fichero
  y para si no es el mismo del plan.
- **La clave del LDAP** solo admite letras, números y `. _ , + = @ % ^ ~ : / ! -`, y los demás
  textos del LDAP no admiten la comilla `'`: la consola los usa en una orden de shell
  (REG-GUI-Seguridad 4.208).
- **El valor de antes** se comprueba al aplicar, como en las vistas. `/cfg/onm.conf` se comprueba
  antes de tocar `cnm_config`: si ha cambiado desde el plan, no se cambia nada.
- `cnm-control export --settings` saca los que tienen valor, sin los secretos (los dice en un
  aviso), para partir de ahí.
- **El sistema** (desde 0.57), escrito directamente, sin los roles de la instalación:
  - `ntpserver`: en `/cfg/cnm_vars.yml`, de donde lo toma el rol `ntp` si se vuelve a ejecutar el
    playbook, y en lo aplicado. En Debian 11, el servidor de la línea `/usr/sbin/ntpdate …` de
    `/etc/cron.hourly/ntpdate`; en Debian 13, `/etc/systemd/timesyncd.conf.d/cnm.conf`
    (`[Time]`, `NTP=…`) y un reinicio de `systemd-timesyncd`. Si lo aplicado no es lo de
    `cnm_vars.yml` (un cambio desde la consola), el plan lo dice y lo vuelve a escribir.
  - `dns_servers` y `dns_search`: en `/etc/resolv.conf`. Solo cambian las líneas `nameserver`, y
    `search` o `domain` (se escribe `search`); `options` y los comentarios se quedan.
  - Varios valores, separados por un espacio: hasta 4 servidores NTP, 3 DNS (glibc usa 3) y 6
    dominios.

## Catálogos: tipos de equipo, de vista y de ticket (desde 0.58)

Los nombres que usan los equipos (`type`), las vistas (`fields.type`) y los tickets de las
alertas, como en la consola (`mod_conf_misc_device_type.php`, `_view_type.php`,
`_ticket_type.php`). Se identifican por el nombre, sin mayúsculas; van antes que las vistas y los
equipos, así que un equipo o una vista del mismo estado puede usar un tipo que se crea en él.

```json
{ "version": 1, "resources": [
  { "kind": "device-type", "name": "Servidores Linux", "apps": ["app_linux_reboot"] },
  { "kind": "device-type", "name": "Routers", "from": "Router" },
  { "kind": "view-type",   "name": "Sedes" },
  { "kind": "ticket-type", "name": "Consulta", "state": "absent" } ] }
```

- **Renombrar** (`"from"`: el nombre que tiene ahora): cambia también el tipo de sus equipos o de
  sus vistas; las alertas guardan el id del tipo de ticket y no cambian. Si ya existe `name` y no
  `from`, ya está hecho; si existen los dos, es un error. Un equipo o una vista del mismo estado
  con el nombre nuevo no tiene cambio propio; con el viejo, es un error.
- **`apps`** (solo `device-type`): las aplicaciones de la barra de sus equipos
  (`devices_types2app`, `type=1`); la lista entera, y tienen que existir (`cnm-control list apps`,
  solo su `aname`, su nombre y su tipo). Sin `apps`, no se tocan. La consola, al guardarlas, borra
  también las filas de `type=0`; `cnm-control` las deja.
- **Borrar** (`"state": "absent"`, solo con `-f`): solo si nada lo usa (la consola dejaría el
  tipo vacío en sus equipos o vistas); si no, el error dice cuántos. Un tipo de equipo se borra con
  todas sus filas de `devices_types2app`. Copia en el directorio de la ejecución y tope
  `max_delete` de 2 por catálogo.
- Los nombres no admiten comillas, `\`, `` ` ``, `;`, `<` ni `>`; hasta 255 caracteres (100 los de
  vista: `cfg_views.type` es `varchar(100)`). Un nombre en dos recursos del mismo catálogo
  (renombrar uno y crear otro con el nombre viejo) son dos pasos.
- `cnm-control list types` (con sus apps), `list viewtypes`, `list ticket-types`; y
  `cnm-control export --catalogs` saca los tres catálogos como estado (y, desde 0.59, los campos).

## Campos de usuario (desde 0.59)

```json
{ "version": 1, "resources": [
  { "kind": "field", "name": "Proveedor", "type": "url" },
  { "kind": "field", "name": "Contactos", "type": "list" },
  { "kind": "field", "name": "Sede principal", "from": "Sede" },
  { "kind": "device", "name": "srv-01", "domain": "local", "ip": "10.0.0.5",
    "fields": { "Contactos": ["ana", "luis"], "Sede principal": "Madrid" } } ] }
```

- `type`: `short`, `long`, `url` o `list`. Obligatorio al crear; sin él, no se cambia. Entre
  `short`, `long` y `url` se cambia (comparten columna); a `list` o desde `list`, no.
- **Crear** es como en la consola: la fila de `devices_custom_types` y la columna
  `columna<id>` de `devices_custom_data` (`varchar(255)`, o `text` la de lista). El `ALTER
  TABLE` no va en una transacción; si falla, se borra la fila.
- **Renombrar** (`"from"`) cambia solo el nombre: la columna y los valores se quedan.
- **Borrar** (`"state": "absent"`, solo con `-f`, y solo borrados de campos en ese estado)
  quita la columna con los valores de todos los equipos: el plan dice cuántos tienen valor, y la
  copia de la ejecución los guarda (`db.sql` devuelve la columna, el campo con su id y los
  valores). Tope `max_delete` de 1.
- **Los equipos** del mismo estado pueden usar un campo que se crea o se renombra en él. Un
  campo de lista lleva una lista de textos (`["ana","luis"]`; en un inventario o con `--set`,
  un texto con `|` entre ellos), y se guarda como la consola, en JSON. Un campo que no es de
  lista lleva un texto.
- `cnm-control list fields` da su tipo y su columna.

## Copiar un dispositivo: `export` y `new profile`

```
bin/cnm-control export --device srv-01.local [-o /tmp/srv-01.json]
bin/cnm-control new profile servidor-tipo --from-device srv-01.local     # /cfg/cnm-control/profiles/servidor-tipo.json
```

Copian el tipo, `critic`, `status`, los campos de usuario, los perfiles organizativos y
las métricas activas de su plantilla (latencia y SNMP) con su monitor; las instancias,
por su clave, una lista por monitor y por título. **No** copian `geodata`, vistas ni lo
que rellena el motor. El título de una instancia que lleva su clave pasa a `{instance}`;
el que no la lleva va tal cual, en un recurso de esa sola instancia. **La community no se escribe nunca**: el `export`
deja fuera SNMP (salvo versión 0) y el perfil no lo lleva; en el inventario van las
columnas `version` y `community`. En el perfil, el título de una métrica lleva `{name}`,
`{domain}` e `{ip}` en lugar de los del origen. Lo que no se puede copiar (una instancia
sin texto o con la misma clave que otra) sale como `AVISO`.

Comprobación: el `export` con `plan -f` sobre el mismo dispositivo, y el perfil con el
propio origen como inventario, tienen que dar `(sin cambios)`. `new profile` no
sustituye un perfil que ya existe sin `--force`.

## Plugins de `/opt/cnm-sp`: el descriptor (`plugin`)

Un plugin de métricas y aplicaciones xagent se describe con un fichero JSON corto por script,
`<plugin>/<módulo>.json`, junto a su script, y de él salen sus ficheros (`update/db/Init/…`, `install`). Sustituye a
`designer/gconf-proxy` (PROY-CNM-Metricas-Nuevas-Plan). No toca la base de datos: el plugin se
instala como siempre, con su `install`.

```
cnm-control plugin import /opt/cnm-sp/tcp-check   # el descriptor desde los ficheros publicados
cnm-control plugin diff   /opt/cnm-sp/tcp-check   # ¿dan sus descriptores las filas de sus ficheros?
cnm-control plugin build  /opt/cnm-sp/tcp-check   # los ficheros desde el descriptor
cnm-control plugin unicos /opt/cnm-sp             # ¿algún subtipo, hparam, script o aplicación en dos plugins?
/opt/cnm-sp/tcp-check/install                     # instalarlo, como siempre
```

```json
{ "version": 1, "plugin": "tcp-check", "module": "linux_metric_tcp_check",
  "script": { "name": "linux_metric_tcp_check.pl", "proxy_type": "linux",
              "params": [ { "prefix": "-n", "descr": "IP", "type": "ip" },
                          { "prefix": "-p", "descr": "Puerto" },
                          { "prefix": "-t", "descr": "Timeout", "default": "2" } ] },
  "defaults": { "apptype": "IPSERV.WWW", "range": "tcp-check" },
  "metrics": [
    { "key": "puerto-8080", "description": "TIEMPO DE RESPUESTA DEL PUERTO 8080/TCP",
      "items": "T (segs)", "vlabel": "T(segs)", "values": { "-p": "8080" },
      "monitors": [ { "cause": "RESPUESTA LENTA EN PUERTO 8080/TCP", "expr": "v1>1", "severity": "2" } ] } ] }
```

- **Lo que no se dice, se pone**: lo que la métrica no dice lo toma de `defaults` y, si no, de
  lo de siempre (`proxy-linux`, `GAUGE`, `STD_AREA`, `lapse` 300…). `params`, `nparams`,
  `iptab`, `myrange` (`range` y sus parámetros), su script y lo del monitor (`mname`, `subtype`,
  `type`, `class`) se calculan.
- **Identificadores estables**: sin `subtype`, `xagt_` y 6 caracteres de `md5(plugin/key)`; un
  monitor sin `monitor`, `s_<subtipo>-` y 8 de `md5(subtipo/causa)`; un parámetro sin `hparam`,
  `md5(script.posición)`, como `gconf-proxy`. Los que ya existen se escriben tal cual.
- **Parámetros de una métrica**: `values` (su valor; si no, el `default` del parámetro),
  `disabled` (con su fila, inactivo) y `omit` (sin su fila).
- **Errores**: una clave desconocida (un nombre mal escrito), un subtipo o un monitor repetido,
  un monitor con un valor (`v4`) que la métrica no tiene en sus `items`, un valor de un parámetro
  que el script no tiene… Cada uno, con su fichero y su métrica.
- **El `_check` del asistente**: `range` es su nombre, y `myrange` lleva los parámetros
  activos. Si el `_check` no los acepta todos, `range_params` dice cuáles recibe (por ejemplo
  `["-n","-u","-p"]` en `wmi-services`: `_check/wmi-check` no acepta `-f`). Vale en la métrica,
  en `defaults` y en la aplicación.
- **Detección por familia** (`"candidates": "1"`, fase 1 del asistente; cnm-docs,
  `PROY-CNM-Metricas-Nuevas-Plan` §4.5): el `myrange` de la métrica lleva al final
  `[-l;Candidatas;$cnm.candidatas;0]`. El motor (`ProvisionLite::Candidates`) cambia ese valor
  por un fichero con las métricas candidatas de la familia (las `cfg` 1 de ese `myrange` y las
  copias con el mismo script), una por línea con su subtipo y sus parámetros que no son
  secretos, y el `_check` devuelve, después de la puerta, los subtipos que aplican al equipo.
  El asistente los propone siempre sin marcar (`include` 0): el usuario decide cuáles monitoriza.
  Solo en una métrica con `range` y `cfg` 1; en un pack no (se une a su familia por el script).
  `plugin test` hace lo mismo con las métricas que prueba y dice cuáles aplican.
- **Credenciales**: un parámetro `"type": "secret"` tiene como valor `$sec.<tipo>.user` o
  `$sec.<tipo>.pwd`, o ninguno, en el script, en `defaults` y en cada métrica y aplicación,
  también si está desactivado. Otro valor es un error: una clave no se escribe en un plugin.
- **Aviso**: un script con métricas o aplicaciones y sin parámetro `"type": "ip"` no se puede
  asociar a dispositivos desde la consola (puede llevar uno ficticio). Sale como `AVISO`, en
  `import`, `diff`, `build` y `test`; no es un error.
- **Versión 2: aplicaciones xagent** (`cfg_monitor_apps`, `cfg_app_param` y su ayuda), en
  `"apps"`, con `"version": 2`. Cada una lleva `aname` y `name`; lo demás, como las métricas:
  `values`, `disabled`, `omit`, `range`, `range_params`, `tip`, y sus campos si no son los de
  siempre (`platform` `*`, `iptab` según tenga parámetro ip, `ready` 1, `format` 1…):

  ```json
  { "version": 2, "plugin": "wmi-services", "module": "linux_app_wmi_services",
    "script": { "name": "linux_app_wmi_services.pl", "params": [ ... ] },
    "apps": [ { "aname": "app_get_services", "name": "OBTENER LOS SERVICIOS WINDOWS",
                "subtype": "Win", "apptype": "SO.WINDOWS", "platform": "win", "range": "wmi-check" } ] }
  ```
- **Versión 3: un pack** (`pack-<producto>`): las métricas de un producto (por ejemplo,
  `pack-mssql`, los servicios de SQL Server) que usan el script de un plugin de técnica
  (`wmi-services`). Lleva `"usa"`, el plugin de técnica, y solo `defaults` y `metrics`; el
  script y sus parámetros se toman del descriptor del mismo módulo en `../<usa>/`:

  ```json
  { "version": 3, "plugin": "pack-mssql", "module": "linux_metric_wmi_services", "usa": "wmi-services",
    "defaults": { "apptype": "SO.WINDOWS", "items": "Running(1)|...", "include": "1" },
    "metrics": [ { "subtype": "custom_562367a7", "description": "Service MSSQLSERVER",
                   "tag": "200.MSSQLSERVER", "values": { "-f": "MSSQLSERVER" } } ] }
  ```

  - **Solo escribe sus métricas** (`cfg_monitor_agent`, `cfg_monitor_param`, monitores y
    ayudas): ni el script ni `cfg_script_param`, y no tiene `xagent/base`, así que `db-manage`
    no borra ni limpia nada del script de la técnica.
  - **Métricas de sistema**: `custom` 0 (no se editan ni se borran en la consola), `iptab` 1 (el
    parámetro ip activo: se pueden asociar), sin `range` ni `myrange` (no las asigna el
    asistente). El subtipo, `custom_<8 hexadecimales>` (el que ya tienen en la consola) o
    `xagt_…`: si se conserva el subtipo y la descripción, las métricas de los equipos son las
    mismas.
  - **Cada métrica con su ayuda** (`"tip"`): la consola solo lista una métrica de agente si
    tiene ayuda, así que en un pack es un error; en los demás plugins, un aviso.
  - **`pre-install`**: `build` escribe uno que falla si la base no tiene el script y los
    parámetros que usan sus métricas (hay que instalar antes el plugin de técnica); `install` lo
    ejecuta antes de `db-manage`. `diff` lo compara.
  - Un pack no se importa (`import` lo rechaza): se escribe su descriptor. `plugin test` usa el
    script de la técnica, `../<usa>/xagent/base`.
- **Unicidad en todo `cnm-sp`** (`plugin unicos DIR`): lee los ficheros de cada plugin de `DIR`
  y da error si un subtipo, un `hparam`, un script o una aplicación está en más de un plugin. Un
  fichero que no es UTF-8 se lee igual (con un carácter de sustitución). rc=0 sin repetidos, 1
  con alguno.
- **Lo que aún no sabe**: aplicaciones SNMP y de latencia, métricas SNMP (`designer/gconf`),
  alertas remotas; `import` las rechaza. Los textos de `lang/<idioma>/` no se leen ni se
  escriben: se mantienen a mano. Los ficheros tienen que estar en UTF-8.

### Probar las métricas antes de instalarlas (`plugin test`)

```
cnm-control plugin test /opt/cnm-sp/tcp-check --device servidor.dominio
cnm-control plugin test DIR --device 10.1.1.1 --metric xagt_004011 --set -p=8080
```

- **Como el crawler**: cada métrica se ejecuta con `Crawler::Xagent` (`modules_supported`, como
  `do_task`), con las filas que da el descriptor: el proxy de `proxy_list`, los parámetros con
  las credenciales del dispositivo y su IP, el script con `sudo -E -u <usuario del proxy>`, los
  valores de cada etiqueta y las funciones de `esp`. Lo único distinto: el script se toma de
  `DIR/xagent/base`, sin instalar nada.
- **Qué comprueba**, en cada métrica: que el script no dé error (lo que el motor cuenta como
  error: salida por stderr o tiempo agotado); que su salida traiga las etiquetas de su `tag`;
  tantos valores como `items`; ninguno sin dato (`-1`, `U`) ni que no sea un número; y, si `esp`
  es solo `MAP(...)`, que el valor de la etiqueta sea uno de los que mapea.
- **El `_check` del asistente**: uno por `range` de las métricas probadas, ejecutado como lo hace
  el asistente (`_check/<range>` junto al plugin, con los parámetros de `myrange`, como root en
  localhost). Enseña lo que da (0: el asistente no asignaría esas métricas) y es un problema si su
  primera línea no es un número.
- `--device`: un dispositivo de CNM (nombre.dominio o IP), o una IP que no lo es (entonces, sin
  credenciales). `--metric` (se repite): solo esas. `--set PREFIJO=VALOR` (se repite): ese valor
  en todas, para probar otro puerto o servicio, por ejemplo; la IP no, que es la de `--device`, y
  una credencial solo con `$sec.<tipo>.user` o `.pwd`. Un parámetro secreto nunca se escribe en
  la salida.
- **Las claves no llegan al log**: antes de ejecutar, las del dispositivo y las de los proxies
  se registran con `log_secret`, y el log del motor (la orden de `SCRIPT_START`) las escribe como
  `****`. El usuario queda visible, como en `actionsd`.
- rc=0 sin problemas, 1 con alguno, 2 si la orden está mal. No se prueban, y se dice: las
  métricas con instancias (`cfg` 2), las `COUNTER` con un `esp` que no es solo `oN` (el motor
  necesita la lectura anterior) y las aplicaciones.
- **Qué hace paso a paso**, qué toca en el appliance y su riesgo:
  `PROC-CNM-cnm-control-Recetas` §3.20 (cnm-docs).

## Pruebas

```
cd /opt/cnm/control
perl -c -Ilib -I/opt/crawler/bin bin/cnm-control
for t in t/*.t; do perl $t || echo "ROJO: $t"; done
```

`t/CTL_flow.t` usa una base y un motor simulados: recorre el código, pero **no**
sustituye la prueba en un appliance de ensayo.
