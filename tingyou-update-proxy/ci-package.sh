#!/usr/bin/env bash
# Run from the proxy directory in the manual release build only.
# Publish only the compiled public site and dependency bundle, with no environment files.
set -euo pipefail
[[ "$GITHUB_ACTIONS" == true && "$GITHUB_EVENT_NAME" == workflow_dispatch ]]
[[ "$GITHUB_REPOSITORY" == tangxl00/tingshu && "$GITHUB_REF_NAME" == release/2.7.7 ]]
out="$RUNNER_TEMP/tingshu-public"
stage="$RUNNER_TEMP/tingshu-scf"
mkdir -p "$out" "$stage"
(
  cd dashboard
  npx --yes pnpm@10.25.0 install --frozen-lockfile --ignore-scripts
  node build.mjs
  cp dist/index.html "$out/"
)
cp verify.js server.js "$stage/"
dashboard/node_modules/.bin/esbuild sources.js --bundle --platform=node --target=node18 --minify --outfile="$stage/sources.js"
# Preserve the deployed statistics provider and keep private telemetry out of the legacy store.
legacy=ebaaaec97bbd042beb1cb3bb4aee4d8b2518c536
git fetch --no-tags --depth=1 origin "$legacy"
git show "$legacy:tingyou-update-proxy/index.js" > "$stage/index.js"
printf '\nexports.catalogRequest = githubRequest;\n' >> "$stage/index.js"
printf '#!/bin/sh\nexport PORT=9000\nexport LEGACY_STATS_TRANSPORT=1\nexec node server.js\n' > "$stage/scf_bootstrap"
chmod 755 "$stage/scf_bootstrap"
STAGE="$stage" node -e "const dir=process.env.STAGE; require(dir+'/sources').validate(require('./sources-v1.json')); require(dir+'/server').createProxyServer().close()"
(cd "$stage" && zip -q "$out/service.zip" scf_bootstrap index.js server.js verify.js sources.js)
(cd "$out" && sha256sum service.zip index.html | tee SHA256SUMS)
# Store generated files in an isolated commit without modifying source branches or the checkout.
export GIT_INDEX_FILE="$RUNNER_TEMP/tingshu-public.index"
for name in index.html service.zip SHA256SUMS; do
  blob=$(git hash-object -w -- "$out/$name")
  git update-index --add --cacheinfo "100644,$blob,$name"
done
tree=$(git write-tree)
commit=$(git -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' commit-tree "$tree" -m "Public deployment assets for $GITHUB_SHA")
git push origin "$commit:refs/heads/deploy/source-service-$GITHUB_RUN_ID"
