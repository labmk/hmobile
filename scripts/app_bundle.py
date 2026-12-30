"""Read the identity of the built iOS app used by a simulator probe."""

import plistlib
from pathlib import Path


def app_bundle_id(app_path):
    with (Path(app_path) / "Info.plist").open("rb") as info:
        return plistlib.load(info)["CFBundleIdentifier"]
