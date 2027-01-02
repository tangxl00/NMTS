// GitHub-hosted-only compact ZIP deployment through the management API.
// Avoids the unreachable temporary COS upload host; artifacts stay remote.
const fs = require('node:fs');
const path = require('node:path');
const {execFileSync} = require('node:child_process');
const {build} = require('./account-deploy/node_modules/esbuild');
const Manager = require('./account-deploy/node_modules/@cloudbase/manager-node');
let stage = 'runner prerequisites';
async function main() {
  const env = process.env;
  if (env.GITHUB_ACTIONS !== 'true' || env.RUNNER_ENVIRONMENT !== 'github-hosted' ||
      env.GITHUB_REPOSITORY !== 'tangxl00/NMTS' || !/^[0-9a-f]{40}$/.test(env.GITHUB_SHA || '')) {
    throw Error('GitHub hosted runner required');
  }
  for (const key of ['NMTS_ACCOUNT_CI_ENV_ID', 'NMTS_ACCOUNT_CI_SECRET_ID',
    'NMTS_ACCOUNT_CI_SECRET_KEY', 'NMTS_ACCOUNT_CI_SESSION_TOKEN']) {
    if (!env[key]) throw Error('Missing temporary deployment configuration');
  }
  if (!/^[0-9a-f]{64}$/.test(env.NMTS_ACCOUNT_SETUP_HASH || '')) throw Error('Missing setup digest');
  const directory = path.join(env.RUNNER_TEMP, 'nmts-account-direct');
  fs.mkdirSync(directory, {recursive: true});
  stage = 'bundle fixed runtime SDK';
  await build({entryPoints: ['cloudfunctions/nmts-auth/index.js'], bundle: true,
    platform: 'node', target: 'node24', format: 'cjs', minify: true,
    outfile: path.join(directory, 'index.js'), logLevel: 'warning'});
  if (typeof require(path.join(directory, 'index.js')).main !== 'function') throw Error('Missing function handler');
  execFileSync('zip', ['-q', '-9', 'function.zip', 'index.js'], {cwd: directory, stdio: 'pipe'});
  const zip = fs.readFileSync(path.join(directory, 'function.zip'));
  if (zip.length > 1500000) throw Error('Compact package exceeds direct API size limit');
  console.log('GitHub runner built compact account package: ' + zip.length + ' bytes');
  const CloudBase = Manager.default || Manager;
  const app = new CloudBase({envId: env.NMTS_ACCOUNT_CI_ENV_ID, region: 'ap-shanghai',
    secretId: env.NMTS_ACCOUNT_CI_SECRET_ID, secretKey: env.NMTS_ACCOUNT_CI_SECRET_KEY,
    token: env.NMTS_ACCOUNT_CI_SESSION_TOKEN});
  stage = 'create isolated nmts-auth function';
  await app.functions.createFunction({force: false, deployMode: 'zip',
    code: {ZipFile: zip.toString('base64')},
    func: {name: 'nmts-auth', description: 'NMTS accounts source ' + env.GITHUB_SHA,
      type: 'Event', handler: 'index.main', runtime: 'Nodejs24.11',
      timeout: 15, memorySize: 512, installDependency: false,
      envVariables: {NMTS_ACCOUNT_SETUP_HASH: env.NMTS_ACCOUNT_SETUP_HASH,
        NMTS_ACCOUNT_DEPLOY_SHA: env.GITHUB_SHA}}});
  console.log('Isolated nmts-auth function creation accepted for source ' + env.GITHUB_SHA);
  fs.appendFileSync(env.GITHUB_STEP_SUMMARY, '## NMTS compact account deployment\nCommit: ' + env.GITHUB_SHA +
    '\nPackage bytes: ' + zip.length + '\nFunction creation accepted. Cloud status and endpoint must be verified separately.\n');
}
main().catch(error => {
  const code = String(error.code || error.name || 'UNKNOWN').replace(/[^A-Za-z0-9_.-]/g, '').slice(0, 80);
  console.error('Account deployment failed during ' + stage + '; code=' + code);
  process.exitCode = 1;
});
