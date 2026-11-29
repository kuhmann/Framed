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

# A landing page, so opening the site in a browser shows the source URL instead of a 404.
page = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Halfstop</title>
<style>
  :root {{ color-scheme: light dark; --bg: #f4f2ee; --fg: #1c1b19; --muted: #6b6760; --card: #fff; --accent: #f5cf3a; }}
  @media (prefers-color-scheme: dark) {{ :root {{ --bg: #121212; --fg: #f1efe9; --muted: #9a958c; --card: #1e1e1e; }} }}
  body {{ margin: 0; background: var(--bg); color: var(--fg); font: 16px/1.5 -apple-system, system-ui, sans-serif; }}
  main {{ max-width: 34rem; margin: 0 auto; padding: 3rem 1rem; }}
  img {{ width: 72px; height: 72px; border-radius: 16px; }}
  h1 {{ margin: 1rem 0 0; font-size: 1.75rem; }}
  p {{ color: var(--muted); }}
  code {{ display: block; background: var(--card); padding: .75rem; border-radius: 10px; word-break: break-all; font-size: .9rem; }}
  button, a.button {{ display: inline-block; margin-top: .75rem; padding: .6rem 1rem; border: 0; border-radius: 999px;
    background: var(--accent); color: #1c1b19; font: inherit; font-weight: 600; text-decoration: none; cursor: pointer; }}
</style>
</head>
<body>
<main>
  <img src="icon.png" alt="">
  <h1>Halfstop {version}</h1>
  <p>Add this source in FlareStore, or any store that reads AltStore sources.</p>
  <code id="src">{site}/source.json</code>
  <button onclick="navigator.clipboard.writeText(document.getElementById('src').textContent).then(() => this.textContent = 'Copied')">Copy source URL</button>
  <p>Or install this build directly:</p>
  <a class="button" href="{download_url}">Download IPA</a>
</main>
</body>
</html>
"""
with open(os.path.join(os.path.dirname(out), "index.html"), "w", encoding="utf-8") as f:
    f.write(page)
