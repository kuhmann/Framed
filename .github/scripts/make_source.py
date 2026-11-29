"""Writes the AltStore-style source that sideloading stores read.

Usage: make_source.py <out.json> <version> <build> <ipa path> <download url> <site url>
"""

import json
import os
import sys
from datetime import datetime, timezone

out, version, build, ipa, download_url, site = sys.argv[1:7]
site = site.rstrip("/")
now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
size = os.path.getsize(ipa)
notes = f"Build {build}."

description = (
    "A camera that finds a well composed frame in your viewfinder and guides you to it, "
    "then develops the shot with film looks, adjustments, effects and borders."
)

app = {
    "name": "Halfstop",
    "bundleIdentifier": "local.halfstop.app",
    "developerName": "Kuhmann",
    "subtitle": "Composed, film toned photos.",
    "localizedDescription": description,
    "iconURL": f"{site}/icon.png",
    "tintColor": "F5CF3A",
    "category": "photo-video",
    "screenshots": [],
    "versions": [
        {
            "version": version,
            "buildVersion": build,
            "date": now,
            "localizedDescription": notes,
            "downloadURL": download_url,
            "size": size,
            "minOSVersion": "17.0",
        }
    ],
    "appPermissions": {
        "entitlements": [],
        "privacy": {
            "NSCameraUsageDescription": "Halfstop uses the camera to frame and take your photos.",
            "NSPhotoLibraryAddUsageDescription": "Halfstop saves developed photos to your library.",
        },
    },
    # Older stores read these flat fields instead of "versions".
    "version": version,
    "versionDate": now,
    "versionDescription": notes,
    "downloadURL": download_url,
    "size": size,
}

source = {
    "name": "Halfstop",
    "identifier": "io.github.kuhmann.halfstop",
    "sourceURL": f"{site}/source.json",
    "iconURL": f"{site}/icon.png",
    "tintColor": "F5CF3A",
    "apps": [app],
    "news": [],
}

with open(out, "w", encoding="utf-8") as f:
    json.dump(source, f, indent=2)
    f.write("\n")
