# Regression validation

The public fork uses a standard Ubuntu runner, with read-only repository permissions and no secrets. The workflow runs each existing Lua regression test in Lua 5.3 and 5.4, Python ACL unit tests, and an isolated actual Mosquitto process on a temporary loopback port. The latter uses synthetic accounts and UUIDs and checks both allowed and denied message delivery, broad subscription filtering, authentication, retained command metadata, real TCP session setup, state publication and LWT. The production Lua MQTT module is exercised through LuaSocket, with a synchronous channel fixture; this is not the Edge cosock scheduler, a physical Zigbee device, or proof of internet-free operation.

Run on an Ubuntu development machine with the dependencies in the workflow:
```sh
for version in 5.3 5.4; do
  for file in test/*_test.lua; do lua$version "$file" || exit 1; done
done
python3 -m unittest discover -s test -p 'test_generate_acl.py' -v
python3 -m unittest discover -s test -p 'test_mosquitto_integration.py' -v
```

No live Mosquitto configuration, production credentials or network addresses are used. Build pinning and actual Edge/hardware tests remain separate gates. Do not merge based on source review alone.

CI uses an isolated Eclipse Mosquitto 2.0.22 container, with a read-only synthetic fixture mount, non-root UID, no Linux capabilities and loopback-only host port. This avoids host-package profile restrictions without changing AppArmor or the system broker. To reproduce this mode locally, pull the image and set `MOSQUITTO_TEST_IMAGE=eclipse-mosquitto:2.0.22` for the integration test. The image tag is versioned, not digest-pinned.

The broker readiness check now requires an authenticated MQTT CONNECT and PINGRESP, not only an open TCP port. The container's synthetic broker log is printed at cleanup. Build verification runs even if another test fails, but artifact publication still requires a successful job.

## Official CLI packaging gate

The first source candidate passed PyYAML checks but SmartThings CLI 3.0.1 rejected seven under-indented continuation lines in the upstream Inovelli `inovelli-vzm30-sn.yml` profile. The Zigbee Switch patch corrects only those seven lines, with exact-match replacements; no capability or fingerprint is changed. CI now downloads the checksum-pinned official Linux CLI, runs `--build-only` (no authentication or upload), checks the resulting ZIP, and publishes both source and Edge package only after success. This gate was missing from the first source build; physical model verification and deployment remain separate.

The official CLI gate reproduced the same error in `inovelli-vzm31-sn.yml`. Inspection of all three Inovelli profiles at the pinned upstream revision found seven under-indented description lines in each of `vzm30`, `vzm31`, and `vzm32`. All 21 lines are now covered by exact-match patches (including contextual replacements for duplicate description lines). The complete official CLI packaging result is the acceptance gate.
