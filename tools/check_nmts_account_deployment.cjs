// Live smoke checks run exclusively on a GitHub hosted runner. They do not
// initialize an owner, register accounts, or submit passwords/invitations.
const assert = require('node:assert/strict');
const fs = require('node:fs');
async function main() {
  assert.equal(process.env.GITHUB_ACTIONS, 'true');
  assert.equal(process.env.RUNNER_ENVIRONMENT, 'github-hosted');
  assert.equal(process.env.GITHUB_REPOSITORY, 'tangxl00/NMTS');
  assert.match(process.env.GITHUB_SHA || '', /^[a-f0-9]{40}$/);
  const deployed = process.env.NMTS_ACCOUNT_DEPLOYED_SHA || process.env.GITHUB_SHA;
  assert.match(deployed, /^[a-f0-9]{40}$/);
  const base = new URL(process.env.NMTS_CLOUD_BASE_URL);
  assert.equal(base.protocol, 'https:');
  assert.ok(!base.username && !base.password && !base.search && !base.hash);
  const endpoint = action => new URL(base.toString().replace(/\/$/, '') + '/accounts/' + action);
  const get = async (action, headers = {}) => {
    const response = await fetch(endpoint(action), {redirect: 'error', cache: 'no-store', headers, signal: AbortSignal.timeout(15000)});
    return {response, data: await response.json()};
  };
  const health = await get('health');
  assert.equal(health.response.status, 200);
  assert.deepEqual(health.data, {ok: true, service: 'nmts-auth', deployment: deployed});
  assert.equal(health.response.headers.get('set-cookie'), null);
  const session = await get('session', {'X-NMTS': '1', 'User-Agent': 'NMTS GitHub verification'});
  assert.equal(session.response.status, 200);
  assert.equal(session.data.user, null);
  assert.ok(['invite', 'open', 'closed'].includes(session.data.mode));
  assert.equal(typeof session.data.setup, 'boolean');
  assert.equal(session.response.headers.get('set-cookie'), null);
  assert.ok(session.response.headers.get('cache-control')?.split(',').map(value => value.trim()).includes('no-store'));
  const denied = await get('session');
  assert.equal(denied.response.status, 403);
  assert.deepEqual(Object.keys(denied.data), ['error']);
  console.log('PASS deployed SHA, database session, independent account path and required client header');
  fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY,
    '## NMTS account deployment\nChecking commit: ' + process.env.GITHUB_SHA +
    '\nActual account deployment commit: ' + deployed +
    '\nDeployed health SHA matches the expected deployment revision. Anonymous database session and required client header passed.\n' +
    'Setup required: ' + session.data.setup + '. Registration mode: ' + session.data.mode + '.\n' +
    'No owner, password, invitation or user account was created by this check.\n');
}
main().catch(() => { console.error('Deployed account verification failed; no credentials or response body logged.'); process.exitCode = 1; });
