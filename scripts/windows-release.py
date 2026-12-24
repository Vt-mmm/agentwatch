#!/usr/bin/env python3
"""Sign and publish Agent Watch for Windows releases.

The private key lives on the release Mac only (docs/releases.md). CI builds the
packages and leaves them in a draft release; this tool checks that they come
from the tagged commit, signs the list of files and publishes the draft.
"""
import argparse
import base64
import getpass
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REPO = "Vt-mmm/agentwatch"
WORKFLOW = f"{REPO}/.github/workflows/windows.yml"
PRODUCT = "agentwatch-windows"
ASSETS = ("AgentWatch-win-arm64.zip", "AgentWatch-win-x64.zip")
MANIFEST, SIGNATURE = "release.json", "release.json.sig"
NOT_SET = "NOT-SET"
EXPONENT = bytes([1, 0, 1])
KEY_BITS = 3072
KEYCHAIN_SERVICE = "agentwatch-windows-release"
DEFAULT_KEY = Path(os.environ.get("AGENTWATCH_WINDOWS_KEY", Path.home() / ".config/agentwatch-signing/windows-release-key.pem"))


class ReleaseError(Exception):
    pass


def output(*args, **kwargs):
    return subprocess.run([str(a) for a in args], check=True, stdout=subprocess.PIPE, **kwargs).stdout


def key_files(root):
    return root / "windows/release-public-key.txt", root / "windows/install.ps1"


INSTALLER_KEY = re.compile(r"(function Get-AgentWatchReleaseKey \{ return ')([^']*)(' \})")


def pinned_key(root=ROOT):
    """The public key the app and the installer carry; both must hold the same one."""
    app, installer = key_files(root)
    key = app.read_text().strip()
    found = INSTALLER_KEY.findall(installer.read_text(encoding="utf-8"))
    if len(found) != 1 or found[0][1] != key:
        raise ReleaseError("windows/install.ps1 and windows/release-public-key.txt carry different release keys")
    if key == NOT_SET:
        raise ReleaseError("The release key is not set: run scripts/windows-release.py keygen on the release Mac")
    if len(base64.b64decode(key, validate=True)) * 8 != KEY_BITS:
        raise ReleaseError(f"The pinned release key is not an RSA-{KEY_BITS} modulus")
    return key


def pin(key, root=ROOT):
    app, installer = key_files(root)
    text = installer.read_bytes().decode("utf-8")
    if len(INSTALLER_KEY.findall(text)) != 1:
        raise ReleaseError("windows/install.ps1 has no Get-AgentWatchReleaseKey line")
    installer.write_bytes(INSTALLER_KEY.sub(lambda m: m[1] + key + m[3], text).encode("utf-8"))
    app.write_bytes((key + "\n").encode())


def passphrase(key_path):
    """From this Mac's Keychain, else asked on the terminal; None for an unencrypted (test) key."""
    if "ENCRYPTED" not in key_path.read_text():
        return None
    if sys.platform == "darwin":
        found = subprocess.run(["security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"], capture_output=True, text=True)
        if found.returncode == 0:
            return found.stdout.strip()
    return getpass.getpass(f"Passphrase of {key_path}: ")


def openssl_key(key_path, secret, command, *args):
    """Run openssl with the private key; its passphrase goes through a pipe, never on the command line."""
    options = {"input": f"{secret}\n".encode()} if secret else {}
    try:
        return output("openssl", command, *(["-passin", "stdin"] if secret else []), *args, stderr=subprocess.PIPE, **options)
    except subprocess.CalledProcessError as error:
        raise ReleaseError(f"openssl could not use {key_path}: wrong passphrase or not a private key") from error


def public_key(key_path, secret=None):
    modulus = openssl_key(key_path, secret, "rsa", "-in", key_path, "-noout", "-modulus").decode().strip()
    return base64.b64encode(bytes.fromhex(modulus.removeprefix("Modulus="))).decode()


def keygen(key_path, secret, root=ROOT):
    if key_path.exists():
        raise ReleaseError(f"{key_path} exists. A new key locks out every installed copy; keep the one you have.")
    if key_files(root)[0].read_text().strip() != NOT_SET:
        raise ReleaseError("This source tree already carries a release key")
    key_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    previous = os.umask(0o077)
    try:
        output("openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", f"rsa_keygen_bits:{KEY_BITS}",
               *(["-aes-256-cbc", "-pass", "stdin"] if secret else []), "-out", key_path,
               stderr=subprocess.DEVNULL, **({"input": f"{secret}\n".encode()} if secret else {}))
        pin(public_key(key_path, secret), root)
    except BaseException:
        # An unfinished file would look like a key on the next try.
        key_path.unlink(missing_ok=True)
        raise
    finally:
        os.umask(previous)


def new_passphrase():
    secret = getpass.getpass("New passphrase for the release key (12 characters or more): ")
    if len(secret) < 12 or secret != secret.strip():
        raise ReleaseError("Use at least 12 characters, without spaces at the ends")
    if getpass.getpass("The same passphrase again: ") != secret:
        raise ReleaseError("The two passphrases differ; no key was made")
    return secret


def der(tag, body):
    size = len(body)
    length = bytes([size]) if size < 128 else bytes([0x80 | (size.bit_length() + 7) // 8]) + size.to_bytes((size.bit_length() + 7) // 8, "big")
    return bytes([tag]) + length + body


def verify(data, signature, key):
    """Check with the pinned public key alone, as an installed copy does."""
    rsa = der(0x30, der(0x02, b"\0" + base64.b64decode(key)) + der(0x02, EXPONENT))
    algorithm = bytes.fromhex("300d06092a864886f70d0101010500")
    spki = der(0x30, algorithm + der(0x03, b"\0" + rsa))
    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        (folder / "key.pem").write_bytes(b"-----BEGIN PUBLIC KEY-----\n" + base64.encodebytes(spki) + b"-----END PUBLIC KEY-----\n")
        (folder / "data").write_bytes(data)
        (folder / "sig").write_bytes(base64.b64decode(signature))
        return subprocess.run(["openssl", "dgst", "-sha256", "-verify", str(folder / "key.pem"), "-signature", str(folder / "sig"),
                               str(folder / "data")], capture_output=True).returncode == 0


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def sign_folder(folder, version, key_path, key):
    """Write release.json and its signature next to the packages."""
    if not key_path.is_file():
        raise ReleaseError(f"No private key at {key_path}")
    missing = [name for name in ASSETS if not (folder / name).is_file()]
    if missing:
        raise ReleaseError("Missing packages: " + ", ".join(missing))
    manifest = {"product": PRODUCT, "version": version,
                "files": [{"name": name, "size": (folder / name).stat().st_size, "sha256": sha256(folder / name)} for name in ASSETS]}
    data = (json.dumps(manifest, indent=2) + "\n").encode()
    (folder / MANIFEST).write_bytes(data)
    signature = base64.b64encode(openssl_key(key_path, passphrase(key_path), "dgst", "-sha256", "-sign", key_path, folder / MANIFEST)).decode()
    if not verify(data, signature, key):
        (folder / MANIFEST).unlink()
        raise ReleaseError("The private key does not match the release key in the source")
    (folder / SIGNATURE).write_bytes((signature + "\n").encode())


def source_version(root=ROOT):
    return re.search(r"<Version>(\d+\.\d+\.\d+)</Version>", (root / "windows/Directory.Build.props").read_text())[1]


def prepare(version, key_path):
    """Download the draft's packages, prove their origin, sign the list."""
    key, tag, folder = pinned_key(), f"windows-v{version}", ROOT / "Releases" / f"windows-{version}"
    revision = output("git", "rev-parse", "HEAD", cwd=ROOT, text=True).strip()
    if output("git", "rev-parse", f"{tag}^{{commit}}", cwd=ROOT, text=True).strip() != revision or source_version() != version:
        raise ReleaseError(f"Check out {tag} first: this must be the reviewed source of version {version}")
    if folder.exists():
        raise ReleaseError(f"{folder} exists; look at it, then remove it to start again")
    folder.mkdir(parents=True)
    try:
        for name in ASSETS:
            output("gh", "release", "download", tag, "--repo", REPO, "--dir", folder, "--pattern", name)
            # Someone who can only edit the release cannot produce this record.
            output("gh", "attestation", "verify", folder / name, "--repo", REPO, "--signer-workflow", WORKFLOW,
                   "--source-ref", f"refs/tags/{tag}", "--source-digest", revision)
        sign_folder(folder, version, key_path, key)
    except BaseException:
        shutil.rmtree(folder)
        raise
    print(f"Signed {folder}. Publish with: scripts/windows-release.py publish {version}")


def publish(version):
    key, tag, folder = pinned_key(), f"windows-v{version}", ROOT / "Releases" / f"windows-{version}"
    data = (folder / MANIFEST).read_bytes()
    manifest = json.loads(data)
    if not verify(data, (folder / SIGNATURE).read_text(), key) or manifest["version"] != version:
        raise ReleaseError("The prepared manifest does not verify")
    for entry in manifest["files"]:
        if sha256(folder / entry["name"]) != entry["sha256"]:
            raise ReleaseError(f"Changed since signing: {entry['name']}")
    output("gh", "release", "upload", tag, folder / MANIFEST, folder / SIGNATURE, "--repo", REPO, "--clobber")
    remote = json.loads(output("gh", "release", "view", tag, "--repo", REPO, "--json", "assets,databaseId,isDraft"))
    digests = {asset["name"]: asset["digest"] for asset in remote["assets"]}
    for name in (*ASSETS, MANIFEST, SIGNATURE):
        if digests.get(name) != "sha256:" + sha256(folder / name):
            raise ReleaseError(f"The uploaded {name} differs from the signed one; the draft stays unpublished")
    # Never "latest": that link is the macOS download.
    output("gh", "api", "--method", "PATCH", f"repos/{REPO}/releases/{remote['databaseId']}", "-F", "draft=false", "-f", "make_latest=false")
    print(f"Published {tag}. Now push main: installed copies read the new version number there.")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    command = commands.add_parser("keygen", help="once: create the private key and pin its public half in the source")
    command.add_argument("--key", type=Path, default=DEFAULT_KEY)
    command.add_argument("--no-passphrase", action="store_true", help="for throwaway test keys only")
    commands.add_parser("check-key", help="fail unless the app and the installer carry the same real release key")
    command = commands.add_parser("sign-folder", help="sign the packages in a folder")
    command.add_argument("folder", type=Path)
    command.add_argument("version")
    command.add_argument("--key", type=Path, default=DEFAULT_KEY)
    command = commands.add_parser("prepare", help="download the draft of a tag, check its origin and sign it")
    command.add_argument("version")
    command.add_argument("--key", type=Path, default=DEFAULT_KEY)
    command = commands.add_parser("publish", help="upload the signature and publish the draft")
    command.add_argument("version")
    args = parser.parse_args()
    if getattr(args, "version", None) and not re.fullmatch(r"\d+\.\d+\.\d+", args.version):
        parser.error("Expected major.minor.patch")
    try:
        if args.command == "keygen":
            keygen(args.key, None if args.no_passphrase else new_passphrase())
            print(f"Private key: {args.key} (back it up, never commit it)\nPublic key written to: " + ", ".join(str(p.relative_to(ROOT)) for p in key_files(ROOT)))
        elif args.command == "check-key":
            pinned_key()
            print("Release key is set.")
        elif args.command == "sign-folder":
            sign_folder(args.folder, args.version, args.key, pinned_key())
        elif args.command == "prepare":
            prepare(args.version, args.key)
        else:
            publish(args.version)
    except (ReleaseError, subprocess.CalledProcessError) as error:
        sys.exit(f"windows-release: {error}")


if __name__ == "__main__":
    main()
