"""Check the pinned bytes, extension manifest, and Mozilla signing markers."""

import base64
import hashlib
import json
import sys
from pathlib import Path
from zipfile import BadZipFile, ZipFile


def check_xpi(path: Path, sha256: str, version: str, addon_id: str) -> None:
    with path.open("rb") as artifact:
        digest = base64.b64encode(hashlib.file_digest(artifact, "sha256").digest())
        if f"sha256-{digest.decode('ascii')}" != sha256:
            raise ValueError("SHA-256 does not match release.json")

        artifact.seek(0)
        with ZipFile(artifact) as archive:
            names = archive.namelist()
            if len(names) != len(set(names)):
                raise ValueError("XPI contains duplicate archive entries")

            manifest = json.loads(archive.read("manifest.json"))
            if manifest.get("version") != version:
                raise ValueError("manifest version does not match release.json")
            gecko = manifest.get("browser_specific_settings", {}).get("gecko", {})
            legacy_gecko = manifest.get("applications", {}).get("gecko", {})
            if gecko.get("id", legacy_gecko.get("id")) != addon_id:
                raise ValueError(f"manifest Gecko ID must be {addon_id}")

            # Presence is only a sanity check. Firefox verifies the signature.
            for marker in ("manifest.mf", "mozilla.sf", "mozilla.rsa"):
                if not archive.read(f"META-INF/{marker}"):
                    raise ValueError(f"empty Mozilla signature marker: {marker}")


if __name__ == "__main__":
    try:
        check_xpi(Path(sys.argv[1]), *sys.argv[2:])
    except (AttributeError, BadZipFile, KeyError, OSError, ValueError) as exc:
        sys.exit(f"Commonplace Firefox XPI: {exc}")
