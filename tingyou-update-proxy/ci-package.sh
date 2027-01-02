#!/usr/bin/env bash
# Runs only on GitHub. Runtime secrets are never bundled.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]
[[ "${GITHUB_REPOSITORY:-}" == tangxl00/NMTS ]]
out="$RUNNER_TEMP/nmts-cloud"
stage="$RUNNER_TEMP/nmts-cloud-stage"
mkdir -p "$out" "$stage"
cp index.js server.js verify.js audio.js ximalaya.js sources.js sources-v1.json package.json "$stage/"
cp -R node_modules "$stage/"
[[ "$GITHUB_SHA" =~ ^[0-9a-f]{40}$ ]]
printf '#!/bin/sh
export PORT=9000
export NMTS_DEPLOY_SHA=%s
exec /var/lang/node24/bin/node server.js
' "$GITHUB_SHA" > "$stage/scf_bootstrap"
chmod 755 "$stage/scf_bootstrap"
(cd "$stage" && zip -qr "$out/service.zip" scf_bootstrap index.js server.js verify.js audio.js ximalaya.js sources.js sources-v1.json package.json node_modules)
(cd "$out" && sha256sum service.zip > SHA256SUMS.txt)
echo "Cloud package stored only in the GitHub run artifact for $GITHUB_SHA."
