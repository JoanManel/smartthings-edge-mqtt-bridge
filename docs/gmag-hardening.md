# GMAG hardening: initial audit and deployment gates

Baseline: upstream commit `15d1ff5df23503d06285078143ca3c6514066d82`. This is a draft engineering change, not a release or an assurance of hardware compatibility.

## First changes
- Carry MQTT RETAIN through the receive path; ignore retained device commands. Retained discovery/state and mirror inputs remain supported. MQTT 3.1.1 cannot identify a retained flag on a live delivery to an existing subscriber; publishers must still never retain commands.
- Validate target component, advertised capability, command and payload. Accept the scalar / JSON formats emitted by Home Assistant discovery. Numeric ranges match the discovery contract (0–100 percent, 2200–6500 K). Other commands are rejected.
- Remove delayed switch/level retries rather than risk overriding subsequent local or remote commands. The upstream driver's own delivery behavior is unchanged. Guard the delayed colour workaround against off, new colour, removal and MQTT session change; require a confirmed cached on state before sending colour.
- Bound incoming MQTT packet length and reject unsupported or malformed PUBLISH headers/topic lengths.
- Add simulated regression cases. They must be executed before deployment; no hardware claim is made.

## Remaining work (deployment blockers)
1. Review MQTT SUBACK, session exceptions, partial I/O, queue limits and reconnect/session races. Add real Mosquitto transport tests.
2. Keep probing offline mains devices; decide a conservative policy for sleeping sensors. Review stale discovery cleanup and cached states.
3. Sanitize diagnostic logs and restrict broker permissions; no secrets or private endpoint configuration in this public fork. TLS is not implemented.
4. Pin upstream SmartThings and community driver revisions; verify generated source/diff, dependencies and exact IKEA fingerprints. Build only required drivers with --public (credentials configured separately).
5. Execute all available offline tests, then test one non-critical light: app control, HA control, actual reports, broker interruption, hub restart, internet disconnected, and driver rollback. Do not install alarm or motion-mirror extensions as part of this pilot.

No changes to the existing hub or live broker are made by this branch. No GitHub Actions workflow is introduced.

## Focused local validation (2026-12-14)

32/32 focused assertions passed using the local Lua 5.4 runtime. The command intake/dispatch and PUBLISH decoder excerpts were copied from commit `a8d21cb48be85eb57d4c5a40f28dbc3735a20184` and checked against the connector-fetched lengths and FNV-1a checksums (5069 bytes / 612787664 and 504 bytes / 47973521, respectively). The harness mocked Edge devices, timers, the command dispatcher and JSON fixtures. It exercised retained replay rejection, invalid commands/ranges, valid commands, delayed colour cancellation, disconnected sessions, removed devices and malformed PUBLISH data. This does not test the real JSON parser, full source suite, MQTT socket/session, Edge runtime or physical devices. Full checkout failed due to unavailable GitHub DNS in the execution environment. No GitHub Actions were used.

## Transport hardening (phase 2)

- Require a successful CONNACK and matching SUBACK for all requested QoS 0 subscriptions before marking the MQTT connection ready. Buffer at most 32 pre-SUBACK publications of at most 16 KiB each; deliver after readiness.
- Tag queued packets with a socket and connection generation. An obsolete writer cannot close a new socket or publish old queued data. On reconnect the bridge republishes discovery and cached state; non-retained events during outages can be lost.
- Limit incoming packet bodies to 256 KiB and queued outgoing data to 1024 packets or 2 MiB (plus at most one in-flight packet). Disconnect and resynchronize on queue overflow. Short successful writes continue on the same socket; any partial error/read timeout closes it.
- Track outstanding PINGREQ and close on missing PINGRESP. Contain session and writer exceptions; prevent duplicate workers. Reconnect backoff is 5–60 seconds. Keep MQTT 3.1.1 QoS 0, no TLS.
- Transport test: `test/mqtt_transport_test.lua` uses simulated cosock sockets/channels and has no external Lua dependencies. 30/30 counted checks passed under Lua 5.4 locally. The bridge's existing test was adapted to the new subscription/queue interface; the full suite and actual cosock/Mosquitto integration have not been executed. Test with Lua 5.3 and actual Edge runtime before deployment.
- Known limits: successful SUBACK does not prove individual publish ACL permissions (MQTT QoS 0); application-level availability, stale discovery cleanup, sleeping sensors and log redaction remain open. No live configuration modified.

## Availability and discovery (phase 3)

- A mains Zigbee/Z-Wave switch-like device with a main refresh capability starts unavailable until an emitted driver event is observed. Cache replay does not count as a new event. Probe on the next 120-second maintenance tick and then after 10 minutes of silence, including while offline; mark offline after 20 minutes of silence. Events from Edge children count for the parent as in upstream. This is a conservative heuristic, not a radio-level health guarantee (drivers can emit synthetic events).
- Do not probe sleeping battery devices or declare them offline on silence alone. Their normal availability represents the MQTT bridge connection; a diagnostic timestamp records the last event observed for physical devices and children. Historical retained values may survive a restart and are not proof of present reachability. If no event has been observed, no timestamp is invented.
- Reconcile obsolete retained discovery configurations for still-assigned devices when profiles change, including after a broker interruption during the same driver runtime. Retain the tombstone set while the device is assigned, and never delete a reintroduced active topic. Removal attempts cleanup if connected; if not queued, record a pending cleanup ID in bridge diagnostics. Do not blindly replay tombstones for a removed device because another driver may now own the same discovery IDs.
- No persistence or delivery acknowledgment for cleanup inventory across driver restart (QoS 0); manual verification/cleanup remains a deployment gate. No automatic deletion of other integrations. No changes to live broker or hub.
- Local pure Lua 5.4 health module tests: 28/28 passed. Integration regression cases in `test/bridge_test.lua` updated; full suite and actual hardware remain untested. The next steps include diagnostic redaction, narrow ACLs, build pinning, and integration tests.

## Credential and ACL hardening (phase 4)

- Replace arbitrary upstream log mirroring with fixed warning/error summaries; retain detailed logs in the original SmartThings logging path. Bridge and transport exceptions use a fixed error vocabulary before MQTT publication; no raw exception strings in the new diagnostic path. This is not a guarantee about upstream logs, device labels, state payloads or SmartThings preference storage.
- Preserve password bytes (including spaces); no trimming. Do not log broker host/port in bridge configuration messages. Keep the existing public/private build modes for now, but require public-mode builds in the pilot; no baked credentials.
- Generate a per-driver ACL fragment using actual UUIDs and component capability IDs. No broad discovery or command grants, no network access/config edits from generator. See `docs/broker-acl.md`. The real broker must verify the broad subscription filter with exact read ACLs; new device/profile metadata requires updating permissions.
- Local validation: 28/28 pure Lua 5.4 security checks; 8/8 Python ACL generator unit tests; 30/30 complete transport module checks rerun. Actual broker/Edge and full bridge tests remain pending. No GitHub Actions used.

## CI validation (phase 5)

Added Ubuntu CI for the complete repository regression suite and isolated Mosquitto integration. See `docs/validation.md`. CI execution status must be checked before approval; no live deployment.

## Real broker CI and pinned pilot source (phase 5/6)

CI run [49418778687](https://github.com/JoanManel/smartthings-edge-mqtt-bridge/actions/runs/49418778687), commit `50986b66d45d4e72187d5ea5ab8c7a6accdb8405`, succeeded: nine Lua suites in each runtime (5.3 and 5.4), eight Python ACL tests, and three real Mosquitto integration tests (LuaSocket sessions in both Lua versions). The packaged Ubuntu broker could not open fixture configuration; an isolated read-only non-root Mosquitto 2.0.22 container solved this. The observed image digest is now pinned. This validates software fixtures and actual TCP/ACL behavior, not Edge scheduling or radio behavior.

The first public pilot source build is pinned to official SmartThings revision `1da459b630365d5343897b3e16e99c86b777c238` and is limited to zigbee-switch. See `docs/pilot.md`. Build CI and exact home device fingerprint/profile verification remain gates. No installation or merge performed.

## Fast local availability (hardware pilot follow-up)

The pilot showed that a powered IKEA bulb emits new events after a refresh, while a refresh with its supply disconnected did not produce new events during the observation window. Once power was restored, refresh again produced events. Reduce the maintenance tick to 10 seconds, silent-device refresh interval to 30 seconds, and offline threshold to 60 seconds since the last emitted event. This replaces the original 120/600/1200 policy above. Keep the existing mains Zigbee/Z-Wave switch + main refresh eligibility and battery exclusion; do not change native SmartThings health or cloud dependencies. Recovery is event-driven; offline devices remain probed every 30 seconds. The target is approximately 60–70 seconds from last event to offline and roughly 30–40 seconds to recover with a responsive device; not guaranteed radio-level timing. On a large installation this increases Zigbee traffic; verify stability before wider rollout. Actual updated Edge package and physical timing remain to be tested.
