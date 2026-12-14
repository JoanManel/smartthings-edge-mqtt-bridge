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
