# Local broker policy for the GMAG pilot

Use one dedicated authenticated Mosquitto account per bridged driver. No anonymous access, no port forwarding, no Internet exposure. MQTT 3.1.1 uses plaintext credentials in this implementation; keep the listener restricted to the hub on a trusted LAN. SmartThings preferences are not a dedicated secret vault. Build with `--public` (no baked credentials) and enter credentials privately. Never publish a private build or commit a secrets file.

Use the actual generated package key (after the same sanitization as `bridge.attach`) and SmartThings device UUIDs and component capability IDs, not Home Assistant entity IDs or device labels.

Copy `examples/acl-manifest.example.json` to an ignored local file named `acl-manifest.local.json` and replace the synthetic values with the actual metadata. No passwords in the manifest.

```sh
python3 scripts/generate_acl.py acl-manifest.local.json > bridge.local.acl
python3 -m unittest discover -s test -p 'test_generate_acl.py'
```

The generator only emits an ACL fragment; it never changes the broker. Its grants are exact for commands, driver diagnostics and HA discovery, and scoped to the assigned UUID for state writes. The pilot excludes the alarm and motion mirror extensions. Unknown capabilities are not granted discovery rights.

Review the generated fragment, existing listener ACLs, password file and firewall. Append the new account sections to the correct existing LAN listener ACL, preserving the existing test account and localhost listener. Use `mosquitto_passwd` interactively, never put passwords in command arguments, chat, shell history or the repository. Back up files first; check broker version/configuration before reloading. The existing `acl_file` syntax is documented at https://mosquitto.org/man/mosquitto-conf-5.html.

The driver currently requests a broad `stbc/#` subscription, but the ACL grants only exact per-device command topics. The real broker must be tested to confirm the subscription is accepted and unauthorized messages are not delivered. If the broker refuses the filter, implement narrower subscription lifecycle before deployment; never widen the read ACL just to make the filter succeed.

Positive and negative integration tests with the actual Mosquitto version are mandatory: own state/discovery writes and command reception; no access to another driver's command/state/discovery, existing monitor topics, or unrelated HA discovery; no publish to command topics; no anonymous login. QoS 0 success is not a publish authorization proof: verify delivery with an authorized observer and broker logs. Preserve old discovery ACLs only as needed for reviewed cleanup after a profile change; revoke them after cleanup. Adding devices requires regenerating and reviewing permissions before migration.

No live broker configuration has been changed. No actual device UUIDs or credentials are in this repository.
