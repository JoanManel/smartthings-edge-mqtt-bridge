#!/usr/bin/env python3
"""Build a public, credential-free source candidate for one Zigbee light driver."""
import hashlib
import json
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[1]
LOCK = json.loads((ROOT / "pilot-lock.json").read_text())
UPSTREAM = LOCK["upstream"]
KEY = LOCK["package_key"]


def run(*args, cwd=ROOT):
    subprocess.run(args, cwd=cwd, check=True)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def main():
    with tempfile.TemporaryDirectory(prefix="bridge-pilot-") as directory:
        tmp = pathlib.Path(directory)
        checkout = tmp / "SmartThingsEdgeDrivers"
        checkout.mkdir()
        run("git", "init", "-q", cwd=checkout)
        run("git", "remote", "add", "origin", UPSTREAM["repository"], cwd=checkout)
        run("git", "fetch", "--depth=1", "--filter=blob:none", "origin", UPSTREAM["commit"], cwd=checkout)
        run("git", "sparse-checkout", "init", "--cone", cwd=checkout)
        run("git", "sparse-checkout", "set", UPSTREAM["driver_path"], cwd=checkout)
        run("git", "checkout", "--detach", "FETCH_HEAD", cwd=checkout)
        actual = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=checkout, text=True).strip()
        require(actual == UPSTREAM["commit"], "upstream commit mismatch")
        src = checkout / UPSTREAM["driver_path"]
        run(sys.executable, str(ROOT / "build.py"), str(src), "--public")
        out = ROOT / "build" / "public" / KEY
        cfg = yaml.safe_load((out / "config.yml").read_text())
        require(cfg["packageKey"] == KEY, "package key changed")
        require(set(cfg["permissions"]) == {"zigbee", "lan"}, "unexpected permissions")
        require((src / "fingerprints.yml").read_bytes() == (out / "fingerprints.yml").read_bytes(),
                "unexpected fingerprint modification")
        init = (out / "src" / "init.lua").read_text()
        require(init.count('require("st_bridge").attach(') == 1, "incorrect bridge attachment")
        require(re.search(r'require\("st_bridge"\)\.attach\((\w+)\)\s+\1:run\(\)', init),
                "bridge not attached immediately before driver run")
        generated = (out / "src" / "st_bridge_config.lua").read_text()
        require(re.fullmatch(r'(?m)--[^\n]*\nreturn \{\n  port = 1883,\n  bridge_key = "' +
                             re.escape(KEY) + r'",\n\}\n', generated),
                "public config contains unexpected fields")
        for module in (ROOT / "bridge").glob("*.lua"):
            require(module.read_bytes() == (out / "src" / module.name).read_bytes(),
                    "bridge module mismatch: " + module.name)
        profiles = list((out / "profiles").glob("*.y*ml"))
        require(profiles, "no profiles")
        for path in profiles:
            profile = yaml.safe_load(path.read_text())
            names = [p.get("name") for p in profile.get("preferences", []) if isinstance(p, dict)]
            require(all(names.count(p) == 1 for p in ("stbMqttHost", "stbMqttPort",
                    "stbMqttUser", "stbMqttPass")), "broker preferences missing or duplicated: " + path.name)
        for path in sorted(out.rglob("*.lua")):
            require(not re.search(r'native_capability_(?:cmds|attrs)_enabled\s*=\s*true', path.read_text()),
                    "native bypass enabled: " + str(path))
            run("luac5.3", "-p", str(path))
        require(not any(p.is_symlink() for p in out.rglob("*")), "unexpected symlink")
        require(not any(p.name in (".st-bridge.json", "acl-manifest.local.json") for p in out.rglob("*")),
                "private file in build")
        # Bundle driver sources separately from provenance and license material.
        package = ROOT / "build" / "pilot"
        package.mkdir(parents=True, exist_ok=True)
        bridge_ref = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
        files = {f"{KEY}/{p.relative_to(out).as_posix()}": p.read_bytes()
                 for p in sorted(out.rglob("*")) if p.is_file()}
        for name in ("LICENSE", "NOTICE"):
            for label, base in (("upstream", checkout), ("bridge", ROOT)):
                if (base / name).is_file():
                    files[f"licenses/{label}-{name}"] = (base / name).read_bytes()
        metadata = {"upstream": UPSTREAM, "bridge_commit": bridge_ref, "package_key": KEY,
                    "kind": "uninstalled driver source candidate",
                    "files": {name: hashlib.sha256(data).hexdigest() for name, data in files.items()}}
        files["provenance.json"] = (json.dumps(metadata, indent=2, sort_keys=True) + "\n").encode()
        archive = package / (KEY + "-source.zip")
        with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as z:
            for name, data in sorted(files.items()):
                entry = zipfile.ZipInfo(name, (1980, 1, 1, 0, 0, 0))
                entry.external_attr = 0o644 << 16
                entry.compress_type = zipfile.ZIP_DEFLATED
                z.writestr(entry, data)
        print(f"Source candidate: {archive}")
        print(f"SHA256: {sha(archive)}")
        print(f"Validated {len(profiles)} profiles; upstream {actual}")
        print("No SmartThings CLI upload, channel enrollment or hardware operation performed.")


if __name__ == "__main__":
    main()
