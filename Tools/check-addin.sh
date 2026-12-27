#!/usr/bin/env bash
# Design 9.1, section 9; ADR-0016: what the pane for Excel may ask of Office.js and of the page. The list is
# Addin/office-allowlist.json, the words are read by Addin/tools/check-addin.mjs. Needs node, nothing else.
set -euo pipefail
cd "$(dirname "$0")/.."
exec node Addin/tools/check-addin.mjs "${1:-Addin}"
