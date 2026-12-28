'use strict';

// Only CloudBase can establish the caller's identity. Never inspect unverified JWT claims.
const ENV = 'tingshu-d2gjera4688800c8e';
const INTROSPECT = 'https://' + ENV + '.api.tcloudbasegateway.com/auth/v1/token/introspect';

exports.verify = async function verify(authorization, request = globalThis.fetch, admin = false) {
  if (typeof authorization !== 'string' || !/^Bearer [A-Za-z0-9._~+/-]+=*$/i.test(authorization)) return 401;
  try {
    const result = await request(INTROSPECT, {
      method: 'GET',
      headers: { Authorization: authorization, Accept: 'application/json' },
      signal: AbortSignal.timeout(4000),
      redirect: 'error',
      cache: 'no-store'
    });
    if ([400, 401, 403].includes(result.status)) return 401;
    if (!result.ok) return 503;
    const info = await result.json();
    // Invalid and revoked tokens can produce an empty object with HTTP 200.
    if (typeof info?.sub !== 'string' || !info.sub.trim()) return 401;
    const scopes = typeof info.scope === 'string' ? info.scope.split(/\s+/) : [];
    if (info.client_id !== ENV || info.sub === 'anon' ||
        !scopes.includes('user') || scopes.includes('anonymous')) return 403;
    if (admin) {
      const hash = require('node:crypto').createHash('sha256').update(info.sub).digest('hex');
      const expected = process.env.SOURCE_ADMIN_SHA256 || require('node:fs').readFileSync(__dirname + '/admin.sha','utf8').trim();
      if (hash !== expected) return 403;
    }
    return 200;
  } catch {
    // Never include request headers, token values or provider responses in public errors.
    return 503;
  }
};

exports.verifyAdmin = authorization => exports.verify(authorization, globalThis.fetch, true);
