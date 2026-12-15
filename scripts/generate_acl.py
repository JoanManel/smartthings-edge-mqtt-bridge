#!/usr/bin/env python3
"""Generate a reviewable Mosquitto acl_file fragment for the physical-device pilot.
No broker access, credentials, configuration writes or network calls.
"""
import argparse
import json
import re
import sys
import uuid

TOKEN = re.compile(r"[A-Za-z0-9_-]{1,80}\Z")
CAP = re.compile(r"[A-Za-z0-9_.-]{1,100}\Z")
BINARY = dict(motionSensor="motion", contactSensor="contact", presenceSensor="presence",
              occupancySensor="occupancy", waterSensor="water", tamperAlert="tamper")
SENSORS = dict(temperatureMeasurement=["temperature"], relativeHumidityMeasurement=["humidity"],
               illuminanceMeasurement=["illuminance"], battery=["battery"], powerMeter=["power"],
               energyMeter=["energy"], voltageMeasurement=["voltage"], ultravioletIndex=["ultravioletIndex"],
               signalStrength=["lqi", "rssi"])
DIAG = ("memory_kb", "uptime_s", "devices", "events", "commands", "reconnects", "last_error", "last_log")


def token(value):
    if not isinstance(value, str) or not TOKEN.fullmatch(value):
        raise ValueError("invalid username, bridge key or component")
    return value


def device_id(value):
    if not isinstance(value, str) or str(uuid.UUID(value)) != value:
        raise ValueError("expected a canonical lowercase SmartThings device UUID")
    return value


def generate(manifest):
    if not isinstance(manifest, dict) or set(manifest) != {"drivers"}:
        raise ValueError("expected drivers object")
    drivers = manifest["drivers"]
    if not isinstance(drivers, list) or not drivers:
        raise ValueError("expected nonempty drivers list")
    users, keys, ids = set(), set(), set()
    output = ["# Generated physical-device bridge ACL fragment; review before applying."]
    for driver in drivers:
        if not isinstance(driver, dict) or set(driver) != {"username", "bridge_key", "devices"}:
            raise ValueError("invalid driver fields")
        user, key = token(driver["username"]), token(driver["bridge_key"])
        if user in users or key in keys:
            raise ValueError("duplicate username or bridge key")
        users.add(user); keys.add(key)
        devices = driver["devices"]
        if not isinstance(devices, list) or not devices:
            raise ValueError("expected nonempty devices list")
        read = {"homeassistant/status"}
        write = {f"stb/_bridge/{key}/status", f"stb/_bridge/{key}/diag"}
        write.update(f"homeassistant/sensor/stb_bridge_{key}_{k}/config" for k in DIAG)
        write.add(f"homeassistant/binary_sensor/stb_bridge_{key}_online/config")
        for dev in devices:
            if not isinstance(dev, dict) or set(dev) != {"id", "components"}:
                raise ValueError("invalid device fields")
            did = device_id(dev["id"])
            if did in ids:
                raise ValueError("duplicate device UUID")
            ids.add(did)
            write.add(f"stb/{did}/#")
            components = dev["components"]
            if not isinstance(components, dict) or "main" not in components:
                raise ValueError("main component required")
            for comp, caps in components.items():
                token(comp)
                if not isinstance(caps, list) or any(not isinstance(c, str) or not CAP.fullmatch(c) for c in caps):
                    raise ValueError("invalid capabilities list")
                caps = set(caps)
                if any(c.startswith("advancelegend34283.sthm") for c in caps):
                    raise ValueError("alarm bridge is outside the physical-device pilot")
                def entity(domain, name):
                    write.add(f"homeassistant/{domain}/stb_{did}_{comp}_{name}/config")
                def command(cap, action):
                    read.add(f"stbc/{did}/{comp}/{cap}/{action}")
                if "switch" in caps:
                    dim = caps & {"switchLevel", "colorControl", "colorTemperature"}
                    entity("light", "light") if dim else entity("switch", "switch")
                    command("switch", "cmd")
                    for cap, action in (("switchLevel", "setLevel"), ("colorControl", "setColor"),
                                        ("colorTemperature", "setColorTemperature")):
                        if cap in dim:
                            command(cap, action)
                for cap, name in BINARY.items():
                    if cap in caps:
                        entity("binary_sensor", name)
                for cap, names in SENSORS.items():
                    if cap in caps:
                        for name in names:
                            entity("sensor", name)
                if caps & {"windowShade", "windowShadeLevel"}:
                    entity("cover", "cover")
                    if "windowShade" in caps:
                        command("windowShade", "cmd")
                    if "windowShadeLevel" in caps:
                        command("windowShadeLevel", "setShadeLevel")
                if "windowShadePreset" in caps:
                    entity("button", "preset"); command("windowShadePreset", "cmd")
                if "button" in caps:
                    entity("event", "button")
                if comp == "main":
                    entity("sensor", "last_event")
                    if "refresh" in caps:
                        entity("button", "refresh"); command("refresh", "cmd")
        output.extend(["", f"user {user}"])
        output.extend(f"topic read {t}" for t in sorted(read))
        output.extend(f"topic write {t}" for t in sorted(write))
    return "\n".join(output) + "\n"


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("manifest", help="local JSON containing driver keys, device UUIDs and profiles")
    args = p.parse_args()
    try:
        with open(args.manifest, encoding="utf-8") as f:
            print(generate(json.load(f)), end="")
    except (OSError, ValueError, TypeError) as exc:
        # Do not echo manifest content (including accidental secret fields).
        print("Invalid manifest or unreadable file; check format.", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
