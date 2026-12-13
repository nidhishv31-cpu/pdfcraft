#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# Use the attributed 1024 px artwork already packaged by the Rust-based edition.
cp "$HERE/../../assets/app-icon/pdfcraft-1024.png" \
   "$HERE/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
