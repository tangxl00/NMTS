// Compare release source with the deployed account revision on GitHub only.
// This reads Git objects; it never deploys code or accesses account records.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const {spawnSync} = require('node:child_process');

const DEPLOYED_SHA = '5c96be27eccb694e5ba03c15f7bbb0d802892313';
const INPUTS = [
  'cloudfunctions/nmts-auth',
  'tools/deploy_nmts_account.cjs',
  'tools/account-deploy/package.json',
  '.github/workflows/nmts-account-direct-deploy.yml'
];
let stage = 'GitHub hosted-runner prerequisites';

function git(args) {
  const result = spawnSync('git', args, {encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'], maxBuffer: 1024 * 1024});
  assert.ok(!result.error && !result.signal, 'Git invocation did not finish');
  return result;
}

function main() {
  const env = process.env;
  assert.equal(env.GITHUB_ACTIONS, 'true');
  assert.equal(env.RUNNER_ENVIRONMENT, 'github-hosted');
  assert.equal(env.GITHUB_REPOSITORY, 'tangxl00/NMTS');
  assert.equal(env.GITHUB_REF, 'refs/heads/main');
  assert.match(env.GITHUB_SHA || '', /^[a-f0-9]{40}$/);
  assert.ok(env.GITHUB_OUTPUT && env.GITHUB_STEP_SUMMARY);

  stage = 'release checkout identity';
  const head = git(['rev-parse', '--verify', 'HEAD']);
  assert.equal(head.status, 0);
  assert.equal(head.stdout.trim(), env.GITHUB_SHA);

  stage = 'deployed revision ancestry';
  assert.equal(git(['merge-base', '--is-ancestor', DEPLOYED_SHA, env.GITHUB_SHA]).status, 0,
    'The deployed revision must be an ancestor of the release');

  stage = 'account deployment input equality';
  assert.equal(git(['diff', '--quiet', '--no-ext-diff', '--no-textconv',
    DEPLOYED_SHA, env.GITHUB_SHA, '--', ...INPUTS]).status, 0,
  'The release must contain the deployed account source and deployment recipe');

  fs.appendFileSync(env.GITHUB_OUTPUT, 'deployed_sha=' + DEPLOYED_SHA + '\n');
  fs.appendFileSync(env.GITHUB_STEP_SUMMARY, [
    '## NMTS release account source', '',
    'Release commit: `' + env.GITHUB_SHA + '`',
    'Actual account deployment commit: `' + DEPLOYED_SHA + '`',
    'The deployed revision is an ancestor of this release. All four deployment input paths are unchanged:',
    ...INPUTS.map(value => '- `' + value + '`'),
    '',
    'Version metadata elsewhere may change without redeploying this account service.',
    'This proves equality of the recorded source inputs, not a new comparison of deployed ZIP bytes.',
    'No function was redeployed and no production account was read or created.', ''
  ].join('\n'));
  console.log('PASS account deployment ancestry and all four release source inputs');
}

try { main(); } catch {
  console.error('Account release source verification failed during ' + stage + '.');
  process.exitCode = 1;
}
