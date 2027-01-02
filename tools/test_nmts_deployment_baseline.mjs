import assert from 'node:assert/strict';
import test from 'node:test';
import { resolveDeploymentBaseline, verifyDeployedHealth } from './nmts_deployment_baseline.mjs';

const sha = '2fe09de02ab9974d26941f66d54ce35e38ae892c';
const marker = 'local-paid-fallback-20270102-v2';

test('the existing commit baseline remains required without an explicit runtime marker', () => {
  for (const source of [undefined, '']) {
    assert.deepEqual(resolveDeploymentBaseline({ NMTS_DEPLOYED_SHA: sha, NMTS_DEPLOYED_SOURCE: source }),
      { source: sha, mode: 'commit-reference', historicalSha: sha });
  }
  for (const invalid of [undefined, '', 'unknown', marker]) {
    assert.throws(() => resolveDeploymentBaseline({ NMTS_DEPLOYED_SHA: invalid }));
  }
});

test('an explicit runtime marker is the sole expected source and retains the historical SHA separately', () => {
  const baseline = resolveDeploymentBaseline({ NMTS_DEPLOYED_SHA: sha, NMTS_DEPLOYED_SOURCE: marker });
  assert.deepEqual(baseline, { source: marker, mode: 'runtime-marker', historicalSha: sha });
  assert.notEqual(baseline.source, sha);
  verifyDeployedHealth({ ok: true, service: 'nmts-cloud', source: marker }, baseline);
  for (const source of [sha, marker + '-changed', undefined, '']) {
    assert.throws(() => verifyDeployedHealth({ ok: true, service: 'nmts-cloud', source }, baseline));
  }
});

test('commit baselines and the complete health response still require an exact match', () => {
  const baseline = resolveDeploymentBaseline({ NMTS_DEPLOYED_SHA: sha });
  const valid = { ok: true, service: 'nmts-cloud', source: sha };
  verifyDeployedHealth(valid, baseline);
  for (const invalid of [
    { ...valid, source: 'a'.repeat(40) },
    { ...valid, source: marker },
    { ...valid, ok: false },
    { ...valid, service: 'another-service' },
    { ...valid, unexpected: true },
    null
  ]) {
    assert.throws(() => verifyDeployedHealth(invalid, baseline));
  }
});

test('runtime markers reject whitespace, control characters and overlong values', () => {
  for (const source of [' ', marker + '\n', '../unexpected', 'x'.repeat(129)]) {
    assert.throws(() => resolveDeploymentBaseline({ NMTS_DEPLOYED_SOURCE: source }));
  }
});
