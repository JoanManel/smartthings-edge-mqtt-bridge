"""Real, local-only Mosquitto tests. All accounts and device IDs are synthetic."""
import os
import pathlib
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import unittest
import uuid

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "scripts"))
from generate_acl import generate

A = "11111111-1111-4111-8111-111111111111"
B = "22222222-2222-4222-8222-222222222222"
ROOT = pathlib.Path(__file__).resolve().parents[1]
AC = f"stbc/{A}/main/switch/cmd"
BC = f"stbc/{B}/main/switch/cmd"
AS = f"stb/{A}/main/switch/switch"
BS = f"stb/{B}/main/switch/switch"
AD = f"homeassistant/switch/stb_{A}_main_switch/config"
BD = f"homeassistant/switch/stb_{B}_main_switch/config"
STATUS = "stb/_bridge/zigbee-switch-mqtt/status"


def u16(n):
    return struct.pack("!H", n)


def string(s):
    b = s.encode()
    return u16(len(b)) + b


def packet(header, body):
    n = len(body)
    length = bytearray()
    while True:
        digit, n = n % 128, n // 128
        length.append(digit | (128 if n else 0))
        if not n:
            return bytes([header]) + length + body


class Client:
    """Small synchronous MQTT 3.1.1 fixture; not the production client."""
    def __init__(self, port, name, username=None, password=None):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=5)
        try:
            flags = 2
            payload = string(name)
            if username is not None:
                flags |= 128
                payload += string(username)
            if password is not None:
                flags |= 64
                payload += string(password)
            self.send(0x10, string("MQTT") + bytes([4, flags]) + u16(30) + payload)
            h, b = self.read()
            assert h == 0x20 and len(b) == 2, (h, b)
            self.rc = b[1]
        except BaseException:
            self.sock.close()
            raise

    def close(self):
        self.sock.close()

    def send(self, h, b):
        self.sock.sendall(packet(h, b))

    def exact(self, n):
        out = bytearray()
        while len(out) < n:
            b = self.sock.recv(n - len(out))
            if not b:
                raise EOFError("broker closed connection")
            out.extend(b)
        return bytes(out)

    def read(self):
        h = self.exact(1)[0]
        n, mult = 0, 1
        for _ in range(4):
            digit = self.exact(1)[0]
            n += (digit & 127) * mult
            if not digit & 128:
                return h, self.exact(n)
            mult *= 128
        raise AssertionError("invalid length")

    def subscribe(self, *topics):
        self.send(0x82, u16(1) + b"".join(string(t) + b"\0" for t in topics))
        h, b = self.read()
        assert h == 0x90 and b == u16(1) + bytes(len(topics)), (h, b)

    def publish(self, topic, payload, retain=False):
        self.send(0x31 if retain else 0x30, string(topic) + payload.encode())

    def message(self):
        h, b = self.read()
        assert h >> 4 == 3 and not h & 6, (h, b)
        n = struct.unpack("!H", b[:2])[0]
        return b[2:2+n].decode(), b[2+n:].decode(), bool(h & 1)

    def barrier(self):
        # Ordered PINGRESP confirms the broker processed previous packets on
        # this connection; publication authorization is tested at a subscriber.
        self.send(0xC0, b"")
        assert self.read() == (0xD0, b"")


class MosquittoTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.image = os.environ.get("MOSQUITTO_TEST_IMAGE")
        for exe in ("docker" if cls.image else "mosquitto", "mosquitto_passwd", "lua5.3", "lua5.4"):
            if not shutil.which(exe):
                raise RuntimeError(f"Required integration dependency missing: {exe}")
        cls.temp = tempfile.TemporaryDirectory(dir=os.environ.get("MOSQUITTO_TEST_ROOT"))
        cls.addClassCleanup(cls.temp.cleanup)
        root = pathlib.Path(cls.temp.name)
        # These fixtures contain only public synthetic credentials. The broker may
        # drop privileges; allow it to traverse and read only this fixture tree.
        root.chmod(0o755)
        pw = root / "passwords"
        for i, (user, password) in enumerate((
            ("observer", "ci-observer-password"),
            ("bridge_light", "ci-light-password"),
            ("bridge_other", "ci-other-password"),
        )):
            subprocess.run(["mosquitto_passwd", "-b"] + (["-c"] if i == 0 else [])
                           + [str(pw), user, password], check=True)
        manifest = {"drivers": [
            {"username": "bridge_light", "bridge_key": "zigbee-switch-mqtt",
             "devices": [{"id": A, "components": {"main": ["switch", "refresh"]}}]},
            {"username": "bridge_other", "bridge_key": "other-mqtt",
             "devices": [{"id": B, "components": {"main": ["switch"]}}]},
        ]}
        acl = root / "acl"
        acl.write_text(generate(manifest) + "\nuser observer\ntopic readwrite #\n")
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            cls.port = s.getsockname()[1]
        conf = root / "mosquitto.conf"
        if cls.image:
            conf.write_text("listener 1883 0.0.0.0\nallow_anonymous false\n"
                            "password_file /fixtures/passwords\nacl_file /fixtures/acl\npersistence false\n")
        else:
            conf.write_text(f"listener {cls.port} 127.0.0.1\nallow_anonymous false\n"
                            f"password_file {pw}\nacl_file {acl}\npersistence false\n")
        for fixture in (pw, acl, conf):
            fixture.chmod(0o644)
        cls.log = (root / "broker.log").open("w+")
        cls.addClassCleanup(cls.log.close)
        cls.container = None
        if cls.image:
            cls.container = "bridge-ci-" + uuid.uuid4().hex
            command = ["docker", "run", "--rm", "--name", cls.container,
                       "--user", "1883:1883", "--cap-drop", "ALL",
                       "--security-opt", "no-new-privileges", "--read-only",
                       "-p", f"127.0.0.1:{cls.port}:1883",
                       "--mount", f"type=bind,source={root},target=/fixtures,readonly",
                       "--entrypoint", "mosquitto", cls.image, "-c", "/fixtures/mosquitto.conf", "-v"]
        else:
            command = ["mosquitto", "-c", str(conf), "-v"]
        cls.broker = subprocess.Popen(command, stdout=cls.log, stderr=subprocess.STDOUT)
        cls.addClassCleanup(cls.stop_broker)
        # Docker's port proxy may accept TCP before the broker is ready.
        # Require a full authenticated MQTT handshake and ordered PINGRESP.
        deadline = time.monotonic() + 30
        last_error = "not ready"
        while time.monotonic() < deadline:
            if cls.broker.poll() is not None:
                cls.log.seek(0)
                raise RuntimeError("Broker exited:\n" + cls.log.read())
            probe = None
            try:
                probe = Client(cls.port, "ci-readiness", "observer", "ci-observer-password")
                if probe.rc != 0:
                    raise RuntimeError(f"Readiness CONNACK rc={probe.rc}")
                probe.barrier()
                break
            except (OSError, EOFError, AssertionError, RuntimeError) as exc:
                last_error = str(exc)
                time.sleep(0.2)
            finally:
                if probe is not None:
                    probe.close()
        else:
            cls.log.seek(0)
            raise RuntimeError(f"Broker readiness failed: {last_error}\n" + cls.log.read())

    @classmethod
    def stop_broker(cls):
        if cls.container:
            subprocess.run(["docker", "rm", "-f", cls.container], stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, check=False, timeout=15)
        if cls.broker.poll() is None:
            cls.broker.terminate()
            try:
                cls.broker.wait(timeout=5)
            except subprocess.TimeoutExpired:
                cls.broker.kill()
                cls.broker.wait()
        # Synthetic fixtures only. Retain the broker's diagnostic output in CI.
        cls.log.seek(0)
        print("\n--- isolated broker log ---\n" + cls.log.read(), flush=True)

    def client(self, name, user=None, password=None, expected=0):
        c = Client(self.port, name, user, password)
        self.addCleanup(c.close)
        self.assertEqual(c.rc, expected)
        return c

    def observer(self, name):
        return self.client(name, "observer", "ci-observer-password")

    def light(self, name):
        return self.client(name, "bridge_light", "ci-light-password")

    def test_authentication(self):
        c = Client(self.port, "anonymous")
        self.addCleanup(c.close)
        self.assertIn(c.rc, (4, 5))
        c = Client(self.port, "bad-password", "bridge_light", "bad")
        self.addCleanup(c.close)
        self.assertIn(c.rc, (4, 5))

    def test_scoped_read_and_write(self):
        observer = self.observer("acl-observer")
        publisher = self.observer("acl-publisher")
        light = self.light("acl-light")
        other = self.client("acl-other", "bridge_other", "ci-other-password")
        observer.subscribe("#")
        light.subscribe("stbc/#", "homeassistant/status")
        other.subscribe("stbc/#")
        # No retained state used here; barriers are the permitted messages.
        for topic in (BS, BD, BC, "homeassistant/sensor/unrelated/config",
                      "gmag1/monitor/test", AC):
            light.publish(topic, "forbidden")
        light.publish(AD, "discovery")
        light.publish(AS, "allowed")
        self.assertEqual(observer.message()[:2], (AD, "discovery"))
        self.assertEqual(observer.message()[:2], (AS, "allowed"))
        other.publish(AS, "forbidden")
        other.publish(BS, "other-allowed")
        self.assertEqual(observer.message()[:2], (BS, "other-allowed"))
        publisher.publish(BC, "other-only")
        publisher.publish(AC, "light-only")
        self.assertEqual(light.message()[:2], (AC, "light-only"))
        self.assertEqual(other.message()[:2], (BC, "other-only"))
        publisher.publish("homeassistant/status", "online")
        self.assertEqual(light.message()[:2], ("homeassistant/status", "online"))
        # Verify state and unrelated discovery cannot be read even after '#'.
        light.subscribe("#")
        publisher.publish(BS, "private-other-state")
        publisher.publish("homeassistant/sensor/unrelated/config", "private-config")
        publisher.publish("gmag1/monitor/test", "private-monitor")
        publisher.publish(AC, "read-barrier")
        self.assertEqual(light.message()[:2], (AC, "read-barrier"))

    def test_lua_transport_with_real_broker(self):
        for version in ("5.3", "5.4"):
            with self.subTest(lua=version):
                publisher = self.observer("lua-pub-" + version)
                observer = self.observer("lua-observer-" + version)
                # Clear previous test retained state before subscribing.
                for topic in (STATUS, AS):
                    publisher.publish(topic, "", True)
                publisher.publish(AC, "old", True)
                publisher.barrier()
                observer.subscribe(STATUS, AS)
                process = subprocess.Popen(
                    ["lua" + version, "test/mqtt_real_session.lua", str(self.port), A],
                    cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
                try:
                    self.assertEqual(observer.message()[:2], (STATUS, "online"))
                    publisher.publish(BC, "unauthorized")
                    publisher.publish(AC, "on")
                    self.assertEqual(observer.message()[:2], (AS, "on"))
                    out, _ = process.communicate(timeout=10)
                    self.assertEqual(process.returncode, 0, out)
                    self.assertIn("OK - Lua MQTT session", out)
                    # Socket closes without DISCONNECT; broker publishes LWT.
                    self.assertEqual(observer.message()[:2], (STATUS, "offline"))
                finally:
                    if process.poll() is None:
                        process.kill()
                        process.communicate()
                    for topic in (AC, STATUS, AS):
                        publisher.publish(topic, "", True)
                    publisher.barrier()
                    observer.close()
                    publisher.close()


if __name__ == "__main__":
    unittest.main()
