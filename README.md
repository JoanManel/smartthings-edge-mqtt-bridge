# SmartThings Edge → MQTT bridge for Home Assistant

Run your SmartThings hub's **Zigbee and Z-Wave devices locally in Home Assistant**, over MQTT,
without the SmartThings cloud, and without re-pairing anything.

The drivers are the regular SmartThings Edge drivers (the official SmartThings ones and
[Mariano's community drivers](https://github.com/Mariano-Github/Edge-Drivers-Beta)), with a small
bridge module built in. The devices keep working in the SmartThings app, in routines and in STHM
exactly as before. In addition, every device shows up in Home Assistant through MQTT discovery, and
Home Assistant controls it directly on the hub, on your LAN.

- **Local**: hub ⇄ MQTT broker ⇄ Home Assistant. It keeps working when the internet is down.
- **Fast**: events usually reach HA ~0.3 s before the SmartThings cloud integration would deliver them.
- **No re-pairing**: you only switch the device's driver in the SmartThings app.
- **Both ways**: state goes to HA. Commands from HA go through the driver's own command handlers, so they
  behave exactly like commands from the SmartThings app.

> Unofficial community project. Not affiliated with Samsung SmartThings, Home Assistant or
> Mariano Colmenarejo. Use at your own risk.

## How it works

Every Edge driver gets the `st_bridge` module attached (one line before `driver:run()`):

- Each capability event the driver emits is also published to MQTT, retained:
  `stb/<device_id>/<component>/<capability>/<attribute>`.
- HA commands arrive on `stbc/<device_id>/<component>/<capability>/<command>` and are injected into the
  driver's capability dispatcher.
- Home Assistant entities are created with **MQTT discovery** from the device profile:
  light, switch, cover, binary_sensor, sensor, event (buttons), button (refresh).
- The hub-side "native" handlers are disabled, because with them the hub would emit events without
  running the Lua code, and the bridge would never see them.
- Every driver also gets a diagnostic device in HA, "ST Bridge <driver>": online, memory, uptime,
  events, commands, MQTT reconnects, and the last warning/error lines of the driver (`… last log`).
  This is useful because the hub's own log is only reachable on the LAN.
- Per-device availability: mains-powered switches (plugs, relays, lamps) that stay silent get a
  refresh after 10 minutes, and become `unavailable` in HA after 20 minutes without an answer.
  Battery devices, covers and sensors are always available.

## Drivers

All drivers are published as "<original name> (MQTT Bridge)". They install **next to** the original
driver (different package key), so you can switch devices one by one and switch back at any time.

| Driver | Based on | Typical devices |
|---|---|---|
| Zigbee Switch (MQTT Bridge) | SmartThings `zigbee-switch` | Zigbee bulbs, plugs, IKEA, Aqara switches |
| Zigbee Button | SmartThings `zigbee-button` | IKEA remotes, buttons |
| Zigbee Contact | SmartThings `zigbee-contact` | door/window sensors |
| Zigbee Humidity Sensor | SmartThings `zigbee-humidity-sensor` | temperature/humidity sensors |
| Zigbee Window Treatment | SmartThings `zigbee-window-treatment` | Zigbee blinds |
| Z-Wave Switch | SmartThings `zwave-switch` | Z-Wave relays, plugs, dimmers |
| Z-Wave Sensor | SmartThings `zwave-sensor` | Z-Wave door/motion sensors |
| Z-Wave Window Treatment | SmartThings `zwave-window-treatment` | Qubino Flush Shutter etc. |
| Zigbee Switch Mc | Mariano `zigbee-switch-v6.5` | SONOFF/eWeLink lamps and plugs, Xiaomi plugs |
| Zigbee Light Multifunction Mc | Mariano `zigbee-light-multifunction-v6` | color/CT bulbs, GLEDOPTO controllers |
| Zigbee Motion Sensor Mc | Mariano `zigbee-motion-sensor-v4` | SONOFF SNZB-06P, Aqara/Xiaomi motion |
| Zigbee Contact Mc | Mariano `zigbee-contact-mc-v3` | Aqara door sensors |
| Z-Wave Switch and Child Mc | Mariano `zwave-switch-mc-v4-childs-edge-config` | Qubino Flush 1/2 relays (2 channels) |
| STHM Bridge | own driver | SmartThings Home Monitor state + arming from HA (see below) |
| HA Motion Mirror | own driver | Home Assistant motion sensors as local SmartThings devices (see below) |

Small fixes on top of upstream are in `patches/` (for example: original Xiaomi `lumi.sensor_motion`
support, GLEDOPTO GL-C-007 white channel, Qubino 2-channel relay false "on" reports, Qubino Flush
Shutter "did not start" guard). LAN devices (Cast, Sonos, Shelly, …) and Matter devices are not
part of this, because Home Assistant has native local integrations for them.

## Installation

### 1. MQTT broker and Home Assistant

- An MQTT broker reachable from the hub, for example the **Mosquitto broker** add-on in Home Assistant.
  Create a user for the bridge (e.g. `st_bridge`), or allow anonymous access.
- The Home Assistant **MQTT** integration, with discovery enabled (this is the default).

### 2. Install the drivers on your hub

Open the channel invitation, sign in with your Samsung account, enroll your hub and install the
drivers you need:

**Channel invitation: https://bestow-regional.api.smartthings.com/invite/Boj0k8L37XlA**

### 3. Switch a device to the bridge driver

In the SmartThings app open the device → ⋮ → *Driver* → *Select a different driver* →
choose the "(MQTT Bridge)" variant of its current driver.
Or with the [SmartThings CLI](https://github.com/SmartThingsCommunity/smartthings-cli):
`smartthings edge:drivers:switch <deviceId> --hub <hubId> --driver <driverId>`.

### 4. Set the broker: once per driver, on any one of its devices

In the SmartThings app open the settings of **one** device that uses the driver
(device → ⋮ → *Settings*) and fill in:

| Setting | Example |
|---|---|
| MQTT broker host | `192.168.1.10` (your Home Assistant / broker IP) |
| MQTT broker port | `1883` |
| MQTT user name | `st_bridge` (empty = anonymous) |
| MQTT password | … |

The driver has one MQTT connection for all its devices. The first device (by id) that has a broker
host set is used, so you only need to fill in the settings on one device per driver. Within about a
minute the "ST Bridge <driver>" device and the entities appear in Home Assistant
(*Settings → Devices & services → MQTT*).

If the broker cannot be reached, the device keeps working in SmartThings, and the bridge retries
with a backoff of up to 60 s. Spaces at the start or end of the values are ignored.

Troubleshooting: the diagnostic device only appears after the first successful connection, so look
at the **broker log** first (Home Assistant: *Settings → Add-ons → Mosquitto broker → Log*):
- `Client st_bridge_<driver> … disconnected: not authorised` → wrong user name or password.
  Phone keyboards like to capitalise the first letter of the user name. Once connected, the
  diagnostic device's *Last log* shows the earlier attempts, with the user name and password length
  (never the password itself). A password with only letters, digits and simple symbols is the
  safest choice.
- No line from the hub at all → wrong host or port, or a firewall. Use the IP address, because the
  hub cannot resolve `.local` names.

### Entity names

The entity ids come from the SmartThings device label, e.g. `light.kitchen_lamp`. If you used the
SmartThings cloud integration before, its entities already own these ids, so the bridge entities will
get a `_2` suffix. Rename them in Home Assistant if needed. Disable the cloud entities, so a device is
not controlled from two places.

## Own drivers

### STHM Bridge

A virtual LAN device that mirrors the SmartThings Home Monitor state (`armedAway` / `armedStay` /
`disarmed`), as a sensor in HA. It also gives HA an `alarm_control_panel`. Edge drivers cannot read or
change STHM, so:

- three SmartThings rules (Rules API, condition: location attribute `Security`) call `setSthmState`
  on the device;
- arming from HA sets a "request" attribute for 5 s, and SmartThings app routines
  ("if STHM request is …") do the actual arming. Disarming needs the PIN set in the device settings,
  so a bare MQTT message cannot disarm (3 wrong PINs → 5 minutes lockout).

The device has to be created as a hub-local virtual device with the virtual devices API
(`executionTarget: LOCAL`). See the comments in `drivers/sthm-bridge/src/init.lua`. This driver needs some
SmartThings API work to set up; the other drivers do not.

### HA Motion Mirror

Shows Home Assistant motion sensors as local SmartThings motion sensors, so the SmartThings app and STHM
can use sensors that HA receives directly (e.g. an alarm panel moved to ESPHome). HA publishes retained
messages:

```
stmirror/<key>/label    "Kitchen motion (HA)"   -> the device is created on first sight
stmirror/<key>/motion   "active" / "inactive"
```

The devices only have the standard `motionSensor` capability, so they cannot be switched from
anywhere: only HA changes them. The driver needs one device to start: create a hub-local virtual device
with this driver once, and delete it after the mirrored devices appear.

## Building from source

```
git clone --depth 1 https://github.com/SmartThingsCommunity/SmartThingsEdgeDrivers.git vendor/SmartThingsEdgeDrivers
git clone --depth 1 https://github.com/Mariano-Github/Edge-Drivers-Beta.git vendor/Edge-Drivers-Beta
pip install pyyaml
python build.py vendor/SmartThingsEdgeDrivers/drivers/SmartThings/zigbee-switch --public
smartthings edge:drivers:package build/public/zigbee-switch-mqtt --channel <yourChannelId>
```

`build.py` works on a copy of the upstream driver: it applies `patches/<driver>/patch.json`, disables
the native handlers, adds the bridge modules and the broker settings to every profile, and attaches
the bridge. `deploy-list.txt` lists the drivers that are published. The patches check that every
replaced text occurs exactly once, so an upstream change cannot silently break a patch.

Without `--public` the broker is baked into the driver from a `.st-bridge.json` file
(`{"host": …, "port": …, "username": …, "password": …}`, path from `ST_BRIDGE_SECRETS`). This is
for private builds only: never publish such a build.

Offline tests (Lua 5.3 on [fengari](https://github.com/fengari-lua/fengari), SmartThings `lua_libs`
from the SmartThingsEdgeDrivers releases in `vendor/lua_libs/`):

```
npm i fengari
node test/run.js                              # bridge
node test/run.js test/public_broker_test.lua  # broker from device settings
```

Notes from deployment:
- Upload with `--channel` but **without** `--hub`, wait ~90 s, then install. An immediate install
  can fail with a 404, and that version then cannot be installed.
- After about 10 uploads in a row the API rate-limits (`TooManyRequestError`); wait a few minutes.

## eWeLink TH01 reporting via MQTT

Only eWeLink TH01 devices expose this configuration protocol. Send non-retained
messages, using the device ID from its existing `stb/<id>/main/...` topics.

| Topic | Payload / purpose |
| --- | --- |
| `stbc/<id>/config/get` | Empty payload; read current Zigbee reporting configuration, without writing |
| `stbc/<id>/config/set` | JSON partial update of reporting settings; configure and read back |
| `stb/<id>/config/state` | Retained JSON with desired and actual reporting values, per-cluster status, Zigbee status codes and attempt count |
| `stb/<id>/config/result` | Non-retained operation outcome (pending, verified, unverified, rejected, busy) |

Example set payload (seconds, degrees Celsius and relative-humidity percentage points):

```json
{
  "temperature": {"min_interval": 10, "max_interval": 300, "reportable_change": 0.1},
  "humidity": {"min_interval": 10, "max_interval": 7200, "reportable_change": 3}
}
```

All fields are optional but at least one must be supplied. Only groups with
at least one supplied field are written and read back for a set, even if the
requested value equals the previous desired value. Get reads both groups.
Minimum intervals
are 10–300 s, maximum intervals 60–7200 s, temperature change 0.1–2.0 °C
in 0.1 °C steps and humidity change 1–10 %RH in whole percentage points.
Invalid updates are rejected atomically; minimum must not exceed maximum.
A new set/get is rejected as busy during an outstanding operation.
Commands delivered by the broker as retained replays are rejected.

Desired values persist on the hub across driver restarts. SmartThings
preferences remain editable: changing a reporting preference overrides the
corresponding MQTT value. MQTT does not edit the preference displayed in the
SmartThings app; consult MQTT state to see the current desired configuration.
If interval bounds conflict after an app edit, the app interval pair takes
precedence. Actual values are not persisted: use get after restarting.

The driver sends ConfigureReporting and reads the configuration back using
ReadReportingConfiguration for temperature and humidity sequentially (one cluster in flight, the next
queued until completion or timeout). State includes the requested groups and
the active cluster; an untouched group retains its previous observation and
is not counted in the current operation result. A
ConfigureReporting ACK alone does not establish verification. A successful
readback matching the desired values is marked verified; different values,
explicit Zigbee errors and no response are shown separately. Three attempts
per cluster at most, with a 120-second timeout; a new measurement report
can accelerate a pending retry after 30 seconds. Sleeping sensors may need
to be woken using the device's normal wake procedure. No periodic writes
continue after the operation is finished. Configuration readback verifies
the values returned by firmware, not the physical reporting behaviour.
See the physical validation below for the observed 0.1 °C reports and
device-dependent timing limitations.

### Home Assistant configuration entities

MQTT discovery creates ten additional entities on the existing TH01 device,
without changing the original temperature/humidity entities or requiring
Home Assistant YAML:

- Six configuration numbers: minimum and maximum reporting intervals and
  reporting threshold for temperature and humidity. The numbers show the
  requested/desired values, not verified Zigbee values.
- Two diagnostic reporting-status sensors (temperature and humidity).
  Their extra attributes contain the last effective min/max interval and
  reportable change read from the device, when available. They are absent
  when readback is unknown or unavailable.
- A configuration button, **Read reporting configuration**, which reads both
  clusters without writing.
- A diagnostic operation-result sensor showing the most recently received
  result and its reason. Results are not retained, so this sensor may be
  unknown after Home Assistant restarts.

Each number sends a non-retained JSON partial update to the existing set
topic. The driver validates and serializes the operation; wait until it
finishes before changing the next field. If the requested minimum and maximum
would conflict, adjust the bounds in an order that keeps them valid, or use
one atomic MQTT set. A desired setting is not a confirmation: check the
reporting-status sensor for `verified` and inspect its readback attributes.
Busy/rejected requests do not change desired values. Discovery/reconnection
only republishes state and entity definitions; it does not write Zigbee
configuration or initiate a read.

On installations using a restricted broker ACL, the bridge account must be
allowed to read the existing get/set command topics and write the state/result
topics, as well as publish the following retained discovery definitions.
Replace `<id>` with the SmartThings device ID; grant only the needed topics
to that device's bridge account. For example, with Mosquitto ACL syntax:

```text
topic read stbc/<id>/config/get
topic read stbc/<id>/config/set
topic write stb/<id>/config/state
topic write stb/<id>/config/result
topic write homeassistant/number/stb_<id>_th01_temperature_min_interval/config
topic write homeassistant/number/stb_<id>_th01_temperature_max_interval/config
topic write homeassistant/number/stb_<id>_th01_temperature_reportable_change/config
topic write homeassistant/number/stb_<id>_th01_humidity_min_interval/config
topic write homeassistant/number/stb_<id>_th01_humidity_max_interval/config
topic write homeassistant/number/stb_<id>_th01_humidity_reportable_change/config
topic write homeassistant/sensor/stb_<id>_th01_temperature_status/config
topic write homeassistant/sensor/stb_<id>_th01_humidity_status/config
topic write homeassistant/sensor/stb_<id>_th01_result/config
topic write homeassistant/button/stb_<id>_th01_read/config
```

The Home Assistant MQTT account needs permission to read these discovery and
state topics and publish get/set commands. Existing broader permissions
may already cover the listed topics. The common bridge/device availability
topics are unchanged.

### Physical validation (2026-12-20)

Tested on one eWeLink TH01 using driver code commit `8bfc0e8` (installed
driver version `2026-12-20T19:32:20.318009257`). Before the MQTT update, a
Zigbee readback reported temperature min/max intervals of 10/7200 s and a
0.5 °C change threshold. The temperature-only MQTT request was:

```json
{"temperature":{"min_interval":10,"max_interval":300,"reportable_change":0.1}}
```

The first attempt returned Zigbee configure and read status 0 (success),
actual values matching the request, and result `verified`. Only temperature
was requested; humidity was not rewritten. In an earlier readback, humidity
was verified at 10/7200 s and 3 %RH.

After warming the sensor and allowing it to cool, the live MQTT subscription
(excluding retained messages) and SmartThings Edge Zigbee log contained
the following 18 matching temperature reports. The log identified
TemperatureMeasurement (cluster 0x0402), ReportAttribute (command 0x0A),
MeasuredValue (attribute 0x0000). Times below are local (UTC+01:00),
rounded/truncated to the seconds shown by the MQTT client.

| Time | Temperature (°C) | Change (°C) | Interval (s) |
| --- | ---: | ---: | ---: |
| 20:46:47 | 27.40 | — | — |
| 20:48:47 | 25.72 | -1.68 | 120 |
| 20:50:47 | 24.55 | -1.17 | 120 |
| 20:52:47 | 23.66 | -0.89 | 120 |
| 20:54:48 | 23.00 | -0.66 | 121 |
| 20:56:48 | 22.49 | -0.51 | 120 |
| 20:58:48 | 22.03 | -0.46 | 120 |
| 21:00:48 | 21.62 | -0.41 | 120 |
| 21:02:48 | 21.30 | -0.32 | 120 |
| 21:05:37 | 20.95 | -0.35 | 169 |
| 21:07:06 | 20.85 | -0.10 | 89 |
| 21:08:37 | 20.64 | -0.21 | 91 |
| 21:10:38 | 20.48 | -0.16 | 121 |
| 21:12:37 | 20.32 | -0.16 | 119 |
| 21:14:37 | 20.20 | -0.12 | 120 |
| 21:16:37 | 20.08 | -0.12 | 120 |
| 21:18:37 | 19.97 | -0.11 | 120 |
| 21:22:47 | 19.87 | -0.10 | 250 |

**Findings:** the configured 0.1 °C threshold is consistent with the physical
reports, including two consecutive-value differences of exactly 0.10 °C.
All 18 temperature values observed in the Zigbee log reached MQTT. Thirteen
of the 17 intervals were 119–121 s, and all observed intervals were below
the configured 300 s maximum.

**Limitations:** the 10 s minimum is not a guaranteed sample or report
period. The observed roughly two-minute cadence suggests device-side
sampling/report scheduling, but its exact firmware mechanism is unknown.
The trace does not establish a strict threshold boundary (no controlled
sub-threshold stimulus), behavior at constant temperature for the full
maximum interval, measurement accuracy, battery-life impact, or behavior
of other TH01 firmware revisions. No claim is made that the sensor can
report every 10 s.

## License and credits

Apache License 2.0, see `LICENSE` and `NOTICE`. The drivers are built from
[SmartThingsEdgeDrivers](https://github.com/SmartThingsCommunity/SmartThingsEdgeDrivers)
(© SmartThings, Apache 2.0) and [Edge-Drivers-Beta](https://github.com/Mariano-Github/Edge-Drivers-Beta)
(© Mariano Colmenarejo, Apache 2.0). All credit for the device support goes to them. This project only
adds the MQTT bridge and the patches listed above.

