#!/bin/bash
# Regenerates Tests/reference.json from the JavaScript original in ../algovivo3d.
set -euo pipefail
cd "$(dirname "$0")/.."
/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc -m tools/js-reference.mjs > Tests/reference.json
echo "wrote Tests/reference.json ($(wc -c < Tests/reference.json) bytes)"
