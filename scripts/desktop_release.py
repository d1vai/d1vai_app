"""Build signed packages, upload to D1V Storage, optionally activate via SSH."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import uuid
import tempfile

import requests
from dotenv import dotenv_values

ROOT = Path(__file__).resolve().parents[1]
NAMES = {"macos": {"arm64": "D1V-AppleSilicon.dmg", "x64": "D1V-Intel.dmg"},
         "windows": {"x64": "D1V-Setup-x64.exe", "arm64": "D1V-Setup-arm64.exe"}}


def build(args):
    if args.platform == "macos":
        out = ROOT / "apple/build/release"
        for arch in args.archs:
            cpu = "apple_silicon" if arch == "arm64" else "intel"
            if not args.no_build:
                subprocess.run([ROOT / f"apple/scripts/build_dmg_{cpu}.sh"], check=True)
            dmg = out / NAMES["macos"][arch]
            subprocess.run(["xcrun", "stapler", "validate", dmg], check=True)
            with tempfile.TemporaryDirectory() as mount:
                subprocess.run(["hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen",
                                "-mountpoint", mount, dmg], check=True)
                try:
                    bundle = Path(mount) / "D1V.app"
                    subprocess.run(["codesign", "--verify", "--strict", "--deep",
                                    '-R=anchor apple generic and identifier "ai.d1v.d1vaiapp" and certificate leaf[subject.OU] = "UYKKNPYQCG"',
                                    bundle], check=True)
                    subprocess.run(["lipo", bundle / "Contents/MacOS/D1V", "-verify_arch",
                                    "arm64" if arch == "arm64" else "x86_64"], check=True)
                    with (bundle / "Contents/Info.plist").open("rb") as f:
                        if plistlib.load(f)["CFBundleShortVersionString"] != args.version:
                            raise ValueError("The DMG version does not match the release")
                finally:
                    subprocess.run(["hdiutil", "detach", mount], check=True)
    else:
        out = ROOT / "winui/artifacts/release" / args.version
        if not args.no_build:
            cmd = ["pwsh", "-NoProfile", "-File", ROOT / "winui/scripts/release.ps1", "-Version", args.version,
                   "-Arch", args.arch, "-Sign", "-BuildDaemon"]
            if args.thumbprint:
                cmd += ["-Thumbprint", args.thumbprint]
            subprocess.run(cmd, check=True, cwd=ROOT / "winui")
        manifest = json.loads((out / "update-manifest.json").read_text(encoding="utf-8-sig"))
        if manifest["version"] != args.version:
            raise ValueError("Windows version mismatch")
        for arch in args.archs:
            path = out / NAMES["windows"][arch]
            digest = next(a["sha256"] for a in manifest["installers"] if a["arch"] == arch)
            if sha(path) != digest.lower():
                raise ValueError("Installer differs from release manifest")
            subprocess.run(["pwsh", "-NoProfile", "-Command",
                            "if ((Get-AuthenticodeSignature -LiteralPath $env:D1V_CHECK).Status -ne 'Valid') {exit 1}"],
                           env={**os.environ, "D1V_CHECK": str(path)}, check=True)
    return out


def sha(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def verify(url, digest):
    with requests.get(url, stream=True, timeout=120) as r:
        if r.status_code != 200 or not r.url.startswith("https://"):
            raise ValueError(f"Anonymous download failed ({r.status_code})")
        h = hashlib.sha256()
        for chunk in r.iter_content(1024 * 1024):
            h.update(chunk)
        if h.hexdigest() != digest:
            raise ValueError("Public download checksum mismatch")


def upload(path, base, key):
    def api(operation, **body):
        r = requests.post(base + "/api/files/upload/" + operation, json=body,
                          headers={"Authorization": "Bearer " + key}, allow_redirects=False, timeout=60)
        if r.status_code != 200 or not r.json().get("success"):
            raise ValueError(f"Storage {operation} failed ({r.status_code})")
        return r.json()["data"]
    init = api("init", filename=path.name, size=path.stat().st_size, visibility="public",
               mimeType="application/octet-stream")
    try:
        if not init["uploadUrl"].startswith("https://"):
            raise ValueError("Expected secure upload URL")
        with path.open("rb") as f:
            r = requests.put(init["uploadUrl"], headers=init["uploadHeaders"], data=f,
                             allow_redirects=False, timeout=300)
        if not 200 <= r.status_code < 300:
            raise ValueError(f"Storage PUT failed ({r.status_code})")
        api("complete", sessionId=init["sessionId"])
    except Exception:
        api("abort", sessionId=init["sessionId"])
        raise
    return base + "/public/files/" + str(uuid.UUID(init["fileId"]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=NAMES)
    parser.add_argument("version")
    parser.add_argument("--arch", choices=["arm64", "x64", "both"], default="both")
    parser.add_argument("--force-update", action="store_true")
    parser.add_argument("--github", action="store_true", help="Verify existing GitHub assets and use outside CN")
    parser.add_argument("--github-tag", help="Existing GitHub release tag (defaults to platform-vVERSION)")
    parser.add_argument("--no-build", action="store_true")
    parser.add_argument("--thumbprint")
    parser.add_argument("--env-file", default=ROOT.parent / ".env.production")
    parser.add_argument("--activate", metavar="USER@HOST", help="Publish manifest to self-hosted API via SSH")
    parser.add_argument("--channel", default="stable")
    args = parser.parse_args()
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", args.version) or not re.fullmatch(r"stable|preview-[a-f0-9]{32}", args.channel):
        parser.error("Use X.Y.Z and stable or preview-<32 lowercase hex digits>")
    if args.github_tag and not re.fullmatch(r"(?:macos-|windows-)?v[0-9]+\.[0-9]+\.[0-9]+", args.github_tag):
        parser.error("Invalid GitHub release tag")
    if args.activate and (args.activate.startswith("-") or not re.fullmatch(r"[\w.@-]+", args.activate)):
        parser.error("Invalid SSH destination")
    if args.channel == "stable" and args.activate and args.arch != "both":
        parser.error("Stable activation requires both architectures")
    config = {**dotenv_values(args.env_file), **os.environ}
    base = config["BACKEND_ADMIN_STORAGE_PROVIDER_API_BASE_URL"].rstrip("/")
    if base != "https://storage.d1v.ai":
        parser.error("Expected https://storage.d1v.ai")
    key = config["BACKEND_ADMIN_STORAGE_PROVIDER_ADMIN_API_KEY"]
    args.archs = list(NAMES[args.platform]) if args.arch == "both" else [args.arch]
    out = build(args)
    items = []
    for arch in args.archs:
        path = out / NAMES[args.platform][arch]
        size = path.stat().st_size
        if not 0 < size <= 1 << 30:
            raise ValueError("Invalid package size")
        digest = sha(path)
        item = dict(arch=arch, size=size, sha256=digest)
        if args.github:
            tag = args.github_tag or f"{args.platform}-v{args.version}"
            if not tag.endswith("v" + args.version):
                raise ValueError("GitHub tag version mismatch")
            # The repository is d1v-app now. Clients up to 2.0.7 accept only its old name,
            # which GitHub redirects: never create another repository called d1vai_app.
            url = f"https://github.com/d1vai/d1vai_app/releases/download/{tag}/{path.name}"
            verify(url, digest)
            item["github"] = url
        item["url"] = upload(path, base, key)
        print(path.name, item["url"], flush=True)
        verify(item["url"], digest)
        items.append(item)
    doc = dict(schema=1, product="d1v-" + args.platform, version=args.version,
               forceUpdate=args.force_update, installers=items)
    data = json.dumps(doc, indent=2).encode()
    name = f"{args.platform}-{args.channel}.json"
    (out / name).write_bytes(data)
    if args.activate:
        command = ('set -eu; cd /opt/d1v/backend-admin/desktop-updates; tmp=$(mktemp .upload.XXXXXXXX); '
                   'cat > "$tmp"; chmod 644 "$tmp"; mv "$tmp" ' + name)
        subprocess.run(["ssh", "-o", "BatchMode=yes", args.activate, command],
                       input=data, check=True)
        print("Activated", name)


if __name__ == "__main__":
    try:
        main()
    except requests.RequestException as exc:
        sys.exit("Network error: " + type(exc).__name__)  # Never log presigned URLs.
