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
