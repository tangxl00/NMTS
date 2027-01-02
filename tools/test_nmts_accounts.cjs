'use strict'

const test = require('node:test')
const assert = require('node:assert/strict')
const {randomBytes} = require('node:crypto')
const {MemoryDb} = require('./nmts_account_fixture.cjs')
const {createHandler, ensureSettings, TABLE, COOKIE} = require('../cloudfunctions/nmts-auth/transport.cjs')
const {digest, DAY} = require('../cloudfunctions/nmts-auth/rules.cjs')
const origin = 'https://nmts.invalid'
const password = 'Only a runner fixture password 2027'
const deployment = 'a'.repeat(40)

function harness(options = {}) {
  const db = options.db || new MemoryDb()
  const key = randomBytes(32).toString('base64url')
  const logs = []
  const handle = createHandler({db, setupHash: digest(key), allowedOrigins: [origin],
    deployment, log: (...args) => logs.push(args), ...options})
  let nextIp = 1
  function client() {
    let cookie = '', id = '', lastCookie = ''
    const ip = '192.0.2.' + nextIp++
    return {
      get token() { return cookie.slice(COOKIE.length + 1) },
      get id() { return id },
      get cookie() { return lastCookie },
      async raw(action, body, extra = {}) {
        const event = {
          path: '/nmts/accounts/' + action,
          httpMethod: action === 'session' ? 'GET' : 'POST',
          headers: {'X-NMTS': '1', 'Content-Type': 'application/json', Cookie: cookie,
            'X-NMTS-Account': id, 'User-Agent': 'NMTS Android', Origin: origin},
          body: JSON.stringify(body || {}),
          requestContext: {identity: {sourceIp: ip}},
          ...extra
        }
        const res = await handle(event)
        const data = JSON.parse(res.body)
        if (res.headers['Set-Cookie']) {
          lastCookie = res.headers['Set-Cookie']
          cookie = lastCookie.split(';')[0]
        }
        if (data.user) id = data.user.id
        return {...res, data}
      },
      async call(action = 'session', body = {}, status = 200) {
        const res = await this.raw(action, body)
        assert.ok([status].flat().includes(res.statusCode), action + ' returned ' + res.statusCode + ': ' + (res.data.error || ''))
        return res.data
      }
    }
  }
  async function owner() {
    const account = client()
    await account.call('setup', {name: '超级管理员', password, key, remember: true})
    return account
  }
  return {db, key, handle, client, owner, logs}
}

test('first owner needs the out-of-band key; initialization and redeployment never overwrite ownership', async () => {
  const h = harness()
  const account = h.client()
  assert.deepEqual(await account.call(), {setup: true, user: null, mode: 'invite'})
  await account.call('setup', {name: '错误管理员', password, key: 'incorrect'}, 403)
  const [one, two] = await Promise.all([
    account.call('setup', {name: '超级管理员', password, key: h.key}, [200, 403]),
    h.client().call('setup', {name: '另一管理员', password, key: h.key}, [200, 403])
  ])
  assert.equal([one, two].filter(value => value.user).length, 1)
  const settings = h.db.rows(TABLE).get('settings')
  assert.equal(settings.mode, 'invite')
  assert.equal(Object.hasOwn(settings, 'setupHash'), false)
  const before = structuredClone(settings)
  await ensureSettings(h.db, digest('changed deployment key'))
  assert.deepEqual(h.db.rows(TABLE).get('settings'), before)
  assert.deepEqual([...h.db.accessed], [TABLE])
  assert.equal(h.logs.length, 0)
})

test('missing setup configuration fails closed without creating a settings document', async () => {
  const db = new MemoryDb()
  const h = harness({db, setupHash: undefined})
  await h.client().call('session', {}, 503)
  assert.equal(db.rows(TABLE).has('settings'), false)
  assert.equal(h.logs[0][0], 'nmts-auth')
  assert.equal(JSON.stringify(h.logs).includes('setupHash'), false)
})

test('invite registration atomically consumes the last slot, supports revocation and expires invitations', async () => {
  const h = harness(), owner = await h.owner()
  const a = h.client(), b = h.client()
  await a.call('register', {name: '用户甲', password}, 400)
  const {codes} = await owner.call('generate', {count: 3, uses: 1, days: 30, ttl: 7})
  const {items} = await owner.call('invites')
  assert.equal(items.length, 3)
  assert.equal(JSON.stringify(items).includes(codes[0]), false)
  const invitationId = code => items.find(value => value.label.startsWith(code.slice(0, 4)) && value.label.endsWith(code.slice(-4))).id
  await owner.call('revoke', {id: invitationId(codes[1])})
  await a.call('register', {name: '用户甲', password, code: codes[1]}, 400)
  h.db.rows(TABLE).get(invitationId(codes[2])).expires = 1
  await a.call('register', {name: '用户甲', password, code: codes[2]}, 400)
  const results = await Promise.all([
    a.call('register', {name: '用户甲', password, role: 'owner', code: codes[0]}, [200, 400]),
    b.call('register', {name: '用户乙', password, role: 'admin', code: codes[0]}, [200, 400])
  ])
  const winner = results.find(value => value.user).user
  assert.equal(results.filter(value => value.user).length, 1)
  assert.equal(winner.role, 'user')
  assert.ok(winner.until > Date.now() + 29 * DAY)
  assert.equal(h.db.rows(TABLE).get(invitationId(codes[0])).used, 1)
})

test('unique names, open/closed registration and role controls remain server enforced', async () => {
  const h = harness(), owner = await h.owner(), a = h.client(), b = h.client()
  await owner.call('mode', {mode: 'open'})
  const result = await Promise.all([
    a.call('register', {name: 'SameName', password}, [200, 409]),
    b.call('register', {name: 'samename', password}, [200, 409])
  ])
  assert.equal(result.filter(value => value.user).length, 1)
  const memberClient = result[0].user ? a : b
  const member = (await memberClient.call()).user
  for (const action of ['users', 'mode', 'audit', 'invites', 'generate', 'overview', 'access', 'role'])
    await memberClient.call(action, {}, 403)
  await owner.call('mode', {mode: 'closed'})
  await h.client().call('register', {name: '新读者', password}, 403)
  await owner.call('role', {id: member.id, role: 'admin'})
  assert.equal((await memberClient.call()).user, null)
  await memberClient.call('login', {name: member.name, password})
  await memberClient.call('role', {id: owner.id, role: 'user'}, 403)
  await memberClient.call('access', {id: owner.id, disabled: true}, 403)
  await memberClient.call('audit', {}, 403)
  await owner.call('role', {id: member.id, role: 'user'})
  const {items} = await owner.call('audit')
  assert.ok(items.some(value => value.what === '撤销管理员权限'))
  assert.equal(JSON.stringify(items).includes(password), false)
})

test('two-device sessions, account switches, password changes and logout invalidate the expected sessions', async () => {
  const h = harness(), owner = await h.owner(), a = h.client(), b = h.client(), c = h.client()
  await owner.call('mode', {mode: 'open'})
  const member = (await a.call('register', {name: '会话用户', password, remember: true})).user
  assert.match(a.cookie, /; Path=\/nmts\/accounts\/; HttpOnly; Secure; SameSite=Strict; Max-Age=2592000$/)
  await b.call('login', {name: member.name, password, remember: false})
  assert.doesNotMatch(b.cookie, /Max-Age/)
  await c.call('login', {name: member.name, password})
  assert.equal((await a.call()).user, null)
  const {devices} = await c.call('devices', {id: member.id})
  assert.equal(devices.length, 2)
  assert.ok(devices.every(value => !Object.hasOwn(value, 'hash')))
  await c.call('disconnect', {id: member.id, device: devices.find(value => !value.current).id})
  assert.equal((await b.call()).user, null)
  const wrongAccount = await c.raw('devices', {id: member.id}, {headers: {
    'X-NMTS': '1', 'Content-Type': 'application/json', Cookie: COOKIE + '=' + c.token, 'X-NMTS-Account': owner.id
  }})
  assert.equal(wrongAccount.statusCode, 409)
  await c.call('password', {previous: password, password: 'The changed fixture password'})
  assert.match(c.cookie, /Max-Age=0$/)
  assert.equal((await c.call()).user, null)
  await c.call('login', {name: member.name, password}, 400)
  await c.call('login', {name: member.name, password: 'The changed fixture password'})
  await c.call('logout')
  assert.equal((await c.call()).user, null)
})

test('disabled, expired users and expired sessions cannot resume; credentials stay out of responses', async () => {
  const h = harness(), owner = await h.owner(), a = h.client()
  await owner.call('mode', {mode: 'open'})
  const member = (await a.call('register', {name: '期限用户', password})).user
  await owner.call('access', {id: member.id, disabled: true})
  assert.equal((await a.call()).user, null)
  await a.call('login', {name: member.name, password}, 403)
  await owner.call('access', {id: member.id, disabled: false})
  await a.call('login', {name: member.name, password})
  h.db.rows(TABLE).get('u' + member.id).until = 1
  assert.equal((await a.call()).user, null)
  await a.call('login', {name: member.name, password}, 403)
  await owner.call('expiry', {id: member.id, days: 0})
  await a.call('login', {name: member.name, password})
  h.db.rows(TABLE).get('u' + member.id).sessions[0].expires = 1
  assert.equal((await a.call()).user, null)
  const {items} = await owner.call('users')
  const text = JSON.stringify(items)
  for (const field of ['sessions', 'salt', 'pw', password, h.key]) assert.equal(text.includes(field), false)
  assert.ok(h.db.rows(TABLE).get('u' + member.id).pw !== password)
})

test('HTTP methods, origins, prefixes, headers, bodies and isolated cookie handling', async () => {
  const h = harness(), account = h.client()
  const event = {path: '/nmts/accounts/session', httpMethod: 'GET', headers: {'X-NMTS': '1'}}
  assert.equal((await h.handle(event)).statusCode, 200)
  assert.equal((await h.handle({...event, path: '/accounts/session'})).statusCode, 200)
  assert.equal((await h.handle({...event, path: '/api/accounts/session'})).statusCode, 404)
  assert.equal((await h.handle({...event, headers: {'X-Reader': '1'}})).statusCode, 403)
  const blocked = await h.handle({...event, headers: {'X-NMTS': '1', Origin: 'https://attacker.invalid'}})
  assert.equal(blocked.statusCode, 403)
  assert.equal(blocked.headers['Access-Control-Allow-Origin'], undefined)
  const preflight = await h.handle({...event, httpMethod: 'OPTIONS', headers: {Origin: origin}})
  assert.equal(preflight.statusCode, 200)
  assert.equal(preflight.headers['Access-Control-Allow-Origin'], origin)
  assert.equal((await h.handle({...event, httpMethod: 'POST'})).statusCode, 405)
  assert.equal((await account.raw('login', {}, {headers: {'X-NMTS': '1', 'Content-Type': 'text/plain'}})).statusCode, 405)
  assert.equal((await account.raw('login', {}, {headers: {'X-NMTS': '1', 'Content-Type': 'application/json-extra'}})).statusCode, 405)
  for (const body of ['null', '[]', '{']) assert.equal((await account.raw('login', {}, {body})).statusCode, 400)
  assert.equal((await account.raw('login', {}, {body: ' '.repeat(8193)})).statusCode, 413)
  const owner = await h.owner()
  const readerCookie = await h.handle({...event, headers: {'X-NMTS': '1', Cookie: '__Secure-reader_sid=' + owner.token}})
  assert.equal(JSON.parse(readerCookie.body).user, null)
  const health = await h.handle({path: '/nmts/accounts/health', httpMethod: 'GET', headers: {'x-cloudbase-context': 'sensitive'}})
  assert.deepEqual(JSON.parse(health.body), {ok: true, service: 'nmts-auth', deployment})
  assert.equal(health.body.includes('sensitive'), false)
})

test('input validation, burst limits and service errors fail without leaking request or database data', async () => {
  const h = harness(), owner = await h.owner(), a = h.client()
  await owner.call('mode', {mode: 'open'})
  for (const name of ['x', 'a b', 'a'.repeat(25)]) await a.call('register', {name, password}, 400)
  for (const value of ['short', ' '.repeat(12), 'x'.repeat(129)])
    await a.call('register', {name: '参数用户', password: value}, 400)
  for (let i = 0; i < 24; i++) await a.call('login', {name: 'x', password}, 400)
  await a.call('login', {name: 'x', password}, 429)
  const db = new MemoryDb()
  db.runTransaction = async () => { throw Object.assign(Error('private database message'), {code: 'DB_UNAVAILABLE'}) }
  const broken = harness({db})
  const res = await broken.client().raw('session', {}, {headers: {'X-NMTS': '1', 'x-cloudbase-context': 'private credentials'}})
  assert.equal(res.statusCode, 503)
  assert.deepEqual(broken.logs, [['nmts-auth', 'DB_UNAVAILABLE']])
  assert.equal(JSON.stringify(res).includes('private'), false)
})
