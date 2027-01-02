import assert from 'node:assert/strict';

export function resolveDeploymentBaseline(env) {
  const configuredSource = env.NMTS_DEPLOYED_SOURCE;
  const historicalSha = env.NMTS_DEPLOYED_SHA;
  if (configuredSource !== undefined && configuredSource !== '') {
    assert.equal(configuredSource, configuredSource.trim(), 'Runtime identifiers must not contain surrounding whitespace');
    assert.match(configuredSource, /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/,
      'NMTS_DEPLOYED_SOURCE must be an explicit, bounded runtime identifier');
    if (historicalSha) assert.match(historicalSha, /^[a-f0-9]{40}$/);
    return { source: configuredSource, mode: 'runtime-marker', historicalSha: historicalSha || null };
  }
  assert.match(historicalSha, /^[a-f0-9]{40}$/);
  return { source: historicalSha, mode: 'commit-reference', historicalSha };
}

export function verifyDeployedHealth(health, baseline) {
  assert.deepEqual(health, { ok: true, service: 'nmts-cloud', source: baseline.source });
}
