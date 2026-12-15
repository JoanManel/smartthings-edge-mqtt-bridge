import copy
import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "scripts"))
from generate_acl import generate

A = "11111111-1111-4111-8111-111111111111"
B = "22222222-2222-4222-8222-222222222222"


def manifest():
    return {"drivers": [
        {"username": "bridge_light", "bridge_key": "zigbee-switch-mqtt", "devices": [
            {"id": A, "components": {"main": ["switch", "switchLevel", "colorTemperature", "refresh"]}}]},
        {"username": "bridge_button", "bridge_key": "zigbee-button-mqtt", "devices": [
            {"id": B, "components": {"main": ["battery"], "button1": ["button"]}}]},
    ]}


class ACLTest(unittest.TestCase):
    def test_scoped_permissions(self):
        light, button = generate(manifest()).split("user bridge_button")
        self.assertIn(f"topic write stb/{A}/#", light)
        self.assertIn(f"topic read stbc/{A}/main/switch/cmd", light)
        self.assertIn(f"topic read stbc/{A}/main/switchLevel/setLevel", light)
        self.assertIn(f"topic write homeassistant/light/stb_{A}_main_light/config", light)
        self.assertIn(f"topic write homeassistant/sensor/stb_{A}_main_last_event/config", light)
        self.assertIn("topic write stb/_bridge/zigbee-switch-mqtt/status", light)
        self.assertIn("topic read homeassistant/status", light)
        self.assertNotIn(B, light)
        self.assertNotIn(A, button)
        self.assertIn(f"topic write homeassistant/event/stb_{B}_button1_button/config", button)
        self.assertIn(f"topic write homeassistant/sensor/stb_{B}_main_battery/config", button)
        self.assertNotIn("topic read stbc/", button)

    def test_styrbar_profile(self):
        components = {"main": ["button", "battery", "firmwareUpdate", "refresh"]}
        components.update({c: ["button"] for c in ("Top", "Bottom", "Left", "Right", "AnyArrow")})
        acl = generate({"drivers": [{"username": "bridge_button", "bridge_key": "ikea-button-tweaks-mqtt",
            "devices": [{"id": A, "components": components}]}]})
        for comp in components:
            self.assertIn(f"topic write homeassistant/event/stb_{A}_{comp}_button/config", acl)
        self.assertIn(f"topic read stbc/{A}/main/refresh/cmd", acl)
        self.assertEqual(len([s for s in acl.splitlines() if s.startswith("topic read stbc/")]), 1)
        self.assertIn("topic write stb/_bridge/ikea-button-tweaks-mqtt/status", acl)

    def test_motion_profile(self):
        acl = generate({"drivers": [{"username": "bridge_motion", "bridge_key": "zigbee-motion-sensor-mqtt",
            "devices": [{"id": A, "components": {"main": ["motionSensor", "battery", "firmwareUpdate", "refresh"]}}]}]})
        self.assertIn(f"topic write homeassistant/binary_sensor/stb_{A}_main_motion/config", acl)
        self.assertIn(f"topic write homeassistant/sensor/stb_{A}_main_battery/config", acl)
        self.assertIn(f"topic write homeassistant/sensor/stb_{A}_main_last_event/config", acl)
        self.assertIn(f"topic write homeassistant/button/stb_{A}_main_refresh/config", acl)
        self.assertIn(f"topic read stbc/{A}/main/refresh/cmd", acl)
        self.assertIn("topic write stb/_bridge/zigbee-motion-sensor-mqtt/status", acl)
        self.assertNotIn("firmwareUpdate", acl)
        self.assertNotIn("switch/cmd", acl)

    def test_no_broad_discovery_or_command_permissions(self):
        acl = generate(manifest())
        for invalid in ("topic write homeassistant/#", "topic read stbc/#", "topic write stbc/", "topic readwrite", "topic write #", "topic read #", "topic write smartthings/#"):
            self.assertNotIn(invalid, acl)

    def test_invalid_user_or_key(self):
        for value in ("#", "+", "x\nuser evil", "x/y", "x y", "", None):
            for field in ("username", "bridge_key"):
                m = manifest(); m["drivers"][0][field] = value
                with self.assertRaises(ValueError):
                    generate(m)

    def test_invalid_device_or_component(self):
        for value in ("#", "../a", "x\nuser evil", A.upper().replace("1", "A"), None):
            m = manifest(); m["drivers"][0]["devices"][0]["id"] = value
            with self.assertRaises(ValueError):
                generate(m)
        m = manifest(); m["drivers"][0]["devices"][0]["components"]["a/#"] = []
        with self.assertRaises(ValueError):
            generate(m)

    def test_duplicates(self):
        for field in ("username", "bridge_key"):
            m = manifest(); m["drivers"][1][field] = m["drivers"][0][field]
            with self.assertRaises(ValueError):
                generate(m)
        m = manifest(); m["drivers"][1]["devices"][0]["id"] = A
        with self.assertRaises(ValueError):
            generate(m)

    def test_alarm_excluded(self):
        m = manifest(); m["drivers"][0]["devices"][0]["components"]["main"].append("advancelegend34283.sthmState")
        with self.assertRaises(ValueError):
            generate(m)

    def test_no_secret_fields(self):
        m = manifest(); m["drivers"][0]["password"] = "synthetic secret"
        with self.assertRaises(ValueError):
            generate(m)

    def test_deterministic(self):
        self.assertEqual(generate(manifest()), generate(copy.deepcopy(manifest())))


if __name__ == "__main__":
    unittest.main()
