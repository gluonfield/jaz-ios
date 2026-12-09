"""Give enabled main archives a distinct, matching app and extension version."""

import json
import os
from pathlib import Path
import re


def stamp(root, environment):
    if environment.get("APP_STORE_ARCHIVE_ENABLED") != "true":
        print("App Store archive versioning is disabled.")
        return
    if environment.get("CI_BRANCH") != "main":
        print("App Store archive versioning only runs on main.")
        return
    if environment.get("CI_PULL_REQUEST_NUMBER"):
        raise ValueError("App Store archive versioning cannot run for a pull request.")
    config = json.loads((root / "release/app-store.json").read_text())
    if environment.get("CI_WORKFLOW") != config["workflow_name"]:
        raise ValueError("App Store archive versioning requires the configured workflow.")
    number = environment.get("CI_BUILD_NUMBER", "")
    prefix = config["version_prefix"]
    if not re.fullmatch(r"[1-9][0-9]{0,17}", number):
        raise ValueError("CI_BUILD_NUMBER must be a positive build number.")
    if not re.fullmatch(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", prefix):
        raise ValueError("version_prefix must contain a major and minor version.")
    project = root / "jaz.xcodeproj/project.pbxproj"
    original = project.read_text()
    updated, marketing_count = re.subn(
        r"MARKETING_VERSION = [0-9.]+;",
        f"MARKETING_VERSION = {prefix}.{number};",
        original,
    )
    updated, build_count = re.subn(
        r"CURRENT_PROJECT_VERSION = [0-9.]+;",
        f"CURRENT_PROJECT_VERSION = {number};",
        updated,
    )
    if marketing_count != 6 or build_count != 6:
        raise ValueError("Expected Debug and Release settings for the app, widget, and share extension; inspect the project before releasing.")
    project.write_text(updated)
    print(f"App and extension archive version: {prefix}.{number} ({number}).")


if __name__ == "__main__":
    stamp(Path(__file__).resolve().parents[1], os.environ)
