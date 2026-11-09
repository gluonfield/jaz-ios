#!/bin/sh
set -eu

cd "$CI_PRIMARY_REPOSITORY_PATH"
python3 -B scripts/stamp_app_store_version.py
