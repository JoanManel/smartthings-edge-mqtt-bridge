# First hardware pilot: Zigbee switch

The candidate uses the official SmartThings `zigbee-switch` driver at the immutable revision in `pilot-lock.json`. This is a new, explicitly selected upstream revision, not a claim that the original bridge developer used that revision. Only the light/switch driver is built; button and motion drivers are later candidates after checking actual model fingerprints.

The source bundle is generated only after CI passes. It is not a SmartThings-hosted package or a signed firmware. It includes the source tree, license/notice material and provenance (both commits and file SHA-256 hashes). No production secrets or private metadata are included. The generated package key is `zigbee-switch-mqtt`; do not install a conflicting package from the original developer's channel.

Before installing:
1. Read the actual bulb manufacturer, model, current driver and capability profile using SmartThings; verify the fingerprint/profile against the pinned source.
2. Confirm current driver can be restored without re-pairing, and keep the existing SmartThings integration/routines intact.
3. Review the CI artifact and build diff. Generate the scoped ACL from the actual UUID and component capabilities locally; do not commit them. Verify the LAN listener and firewall and create a dedicated account.
4. Create our own channel and package the extracted driver directory using the SmartThings CLI with a privately authenticated session. Do not publish or install alarm/motion mirror drivers in this pilot.
5. Switch only the selected light and verify actual reports, switch/dimming/temperature as supported, reboot/reconnect, local routines, broker interruption and no-WAN operation. Revert to the original driver if a test fails.

The CI container test uses real Mosquitto with synchronous LuaSocket, not actual Edge cosock. Edge runtime compatibility and physical response remain unverified. No hub or broker changes are made by this source build.

## Second driver pilot: IKEA TRADFRI motion sensor

The `pilot-motion-lock.json` pins the same official upstream revision for `drivers/SmartThings/zigbee-motion-sensor`. Build with `python3 scripts/build_pilot.py motion`; the default switch build remains unchanged. The separate package key is `zigbee-motion-sensor-mqtt`. Preserve all fingerprints, the IKEA subdriver's source and motion-battery profile components. No custom Xiaomi/community patch is applied. The IKEA handler emits active on OnWithTimedOff and inactive via its original timer; the timer event is not evidence of fresh radio traffic. Keep native battery configuration and firmwareUpdate capability in SmartThings; firmware update is not mapped to MQTT. Bridge motion/battery states are retained; last_event is diagnostic (including synthetic timer events), and manual refresh is available but not automatically invoked for battery devices. Availability reflects the bridge connection, not verified radio reachability. Verify real active/inactive, battery reports, native routines and no-WAN operation before wider migration. Use a separate MQTT account and scoped ACL; retain the official driver for rollback.

Hardware switch pilot follow-up: both lights discovered and controlled locally, native kitchen motion routine still worked after switch driver change. One physical power-cut experiment detected unavailable at 56 seconds and recovery at 5 seconds (approximately 5-second sampling; not guarantees). Longer-term and no-WAN tests remain outstanding.

## Third pilot: IKEA STYRBAR (Mocelet)

Pin the public Apache-2.0 `mocelet/edge-drivers-buttons` revision `a20bb52a4e956a5c1d3a166ba3ce964d62898e36`, using its full `ikea-button-tweaks-combo` source. The public source covers more models than the originally installed STYRBAR-specific binary; byte-identical equivalence to that binary is not claimed. Preserve all original fingerprints, six STYRBAR components, preferences and community handler files; attach the bridge immediately before run. Keep upstream attribution and license in the source artifact. No device-specific radio logic rewritten. New independent package key `ikea-button-tweaks-mqtt`. Extend common discovery event types with `pushed_4x`, `pushed_5x`, `pushed_6x`; no replay of button events, including on HA birth. Existing deployed light/motion packages need no update. Test with the four HA remote automations disabled and verify no direct SmartThings routine uses this remote before physically pressing it. No automation changes or live migration by the build. Keep original driver installed; compare single/held and optional enabled event types before migrating HA triggers. Do not enable multi-tap, repeat or release settings if previously disabled.
