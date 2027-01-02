// Runs only on a GitHub hosted runner. No artifact leaves GitHub except the
// one-time PUT to CloudBase's function upload URL issued for this deployment.
const fs = require('node:fs');
const path = require('node:path');
const {execFileSync} = require('node:child_process');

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
      Object.entries(supplied).some(([name, value]) => !/^[A-Za-z0-9-]+$/.test(name) ||
        typeof value !== 'string' || /[\r\n]/.test(value))) {
    throw new Error('Invalid upload headers');
  }
  // curl honors the runner's network proxy configuration and selects IPv4.
  // Keep the single-use Authorization header in a runner-only private file.
  const directory = fs.mkdtempSync(path.join(process.env.RUNNER_TEMP, 'nmts-upload-'));
  const headerFile = path.join(directory, 'headers');
  try {
    fs.writeFileSync(headerFile, Object.entries({'Content-Type': 'application/zip', ...supplied})
      .map(([name, value]) => name + ': ' + value).join('\n') + '\n', {mode: 0o600});
    let status;
    try {
      status = execFileSync('curl', ['--silent', '--show-error', '--ipv4',
        '--connect-timeout', '20', '--max-time', '120', '--request', 'PUT',
        '--url', target.href, '--header', '@' + headerFile,
        '--upload-file', process.argv[2], '--output', '/dev/null', '--write-out', '%{http_code}'],
      {encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe']});
    } catch (error) {
      throw new Error('CloudBase upload failed: curl exit ' + (Number.isInteger(error.status) ? error.status : 'unknown'));
    }
    if (!/^2[0-9]{2}$/.test(status)) throw new Error('CloudBase upload failed with status ' + status.replace(/[^0-9]/g, ''));
  } finally { fs.rmSync(directory, {recursive: true, force: true}); }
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
