// Runs only on a GitHub hosted runner. No artifact leaves GitHub except the
// one-time PUT to CloudBase's function upload URL issued for this deployment.
const fs = require('node:fs');

async function main() {
  if (process.env.GITHUB_ACTIONS !== 'true' || process.env.RUNNER_ENVIRONMENT !== 'github-hosted') {
    throw new Error('Function packages may only be uploaded by a GitHub hosted runner');
  }
  const target = new URL(process.env.NMTS_ACCOUNT_UPLOAD_URL);
  if (target.protocol !== 'https:' || target.username || target.password ||
      !/\.(?:myqcloud\.com|tencentcos\.cn)$/.test(target.hostname)) {
    throw new Error('A CloudBase-issued HTTPS upload URL is required');
  }
  const supplied = JSON.parse(process.env.NMTS_ACCOUNT_UPLOAD_HEADERS || '{}');
  if (!supplied || typeof supplied !== 'object' || Array.isArray(supplied) ||
      Object.values(supplied).some(value => typeof value !== 'string')) {
    throw new Error('Invalid upload headers');
  }
  const response = await fetch(target, {
    method: 'PUT', redirect: 'error', signal: AbortSignal.timeout(150000),
    headers: { 'Content-Type': 'application/zip', ...supplied },
    body: fs.readFileSync(process.argv[2]),
  });
  if (!response.ok) throw new Error('CloudBase upload failed with status ' + response.status);
  console.log('Function package uploaded from the GitHub hosted runner.');
  fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY,
    '\nAccount function source uploaded directly from GitHub. Commit: ' + process.env.GITHUB_SHA + '\n');
}
main().catch(error => {
  // Do not log fetch errors: they can contain signed upload URLs or headers.
  const code = error.cause?.code || error.code || error.name;
  const safeCode = typeof code === 'string' && /^[A-Z_a-z0-9]{1,40}$/.test(code) ? code : 'UNKNOWN';
  console.error(error.message.startsWith('CloudBase upload failed') ? error.message : 'Account function upload failed: ' + safeCode);
  process.exitCode = 1;
});
