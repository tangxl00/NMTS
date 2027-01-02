// Only GitHub's hosted runner handles the deployment package. Never log upload credentials.
import assert from 'node:assert/strict';
import { readFile, appendFile } from 'node:fs/promises';
import { join } from 'node:path';
assert.equal(process.env.GITHUB_ACTIONS, 'true');
assert.equal(process.env.RUNNER_ENVIRONMENT, 'github-hosted');
assert.equal(process.env.GITHUB_REPOSITORY, 'tangxl00/NMTS');
try {
  const config = JSON.parse(process.env.NMTS_FUNCTION_UPLOAD || '{}');
  assert.equal(config.sourceSHA, process.env.GITHUB_SHA);
  const url = new URL(config.uploadUrl);
  assert.ok(url.protocol === 'https:' && !url.username && !url.password && !url.hash);
  assert.ok(url.hostname.endsWith('.myqcloud.com') || url.hostname.endsWith('.tencentcos.cn'));
  const body = await readFile(join(process.env.RUNNER_TEMP, 'nmts-cloud', 'service.zip'));
  assert.ok(body.length > 0 && body.length < 20 * 1024 * 1024);
  const response = await fetch(url, { method: 'PUT', redirect: 'error',
    signal: AbortSignal.timeout(60000), body,
    headers: { ...config.uploadHeaders, 'Content-Type': 'application/zip' } });
  if (!response.ok) throw new Error('Upload was not accepted');
  console.log('Verified function package uploaded to the prepared staging object.');
  await appendFile(process.env.GITHUB_STEP_SUMMARY, `Function staging upload completed for ${process.env.GITHUB_SHA}. No deployment credentials or package contents were logged.\n`);
} catch {
  console.error('Prepared function upload failed. Refresh the short-lived staging authorization and rerun this job.');
  process.exitCode = 1;
}
