'use strict'

// Execute only on a GitHub hosted runner with temporary server credentials.
// This exercises the unchanged account service against a separate collection.
// No production HTTP endpoint, account, setup key or collection is accessed.
const fs = require('node:fs')
const path = require('node:path')
const {randomBytes} = require('node:crypto')
const {accounts} = require('../cloudfunctions/nmts-auth/service.cjs')
const {digest, codeOf, DAY} = require('../cloudfunctions/nmts-auth/rules.cjs')

const TABLE = 'nmts_accounts_ci'
const repository = 'tangxl00/NMTS'
const env = process.env
const cleanupOnly = process.argv[2] === '--cleanup'
let step = 'runner prerequisites'

function check(condition, message) {
  if (!condition) throw new Error(message)
}

function requireRunner() {
  check(env.GITHUB_ACTIONS === 'true' && env.RUNNER_ENVIRONMENT === 'github-hosted',
    'Live account tests require a GitHub hosted runner')
  check(env.GITHUB_REPOSITORY === repository, 'Unexpected repository')
  check(/^\d+$/.test(env.GITHUB_RUN_ID || '') && /^\d+$/.test(env.GITHUB_RUN_ATTEMPT || ''),
    'Missing workflow run identity')
  check(/^[0-9a-f]{40}$/.test(env.GITHUB_SHA || ''), 'Missing source commit')
  check(env.RUNNER_TEMP && path.isAbsolute(env.RUNNER_TEMP), 'Missing runner temporary directory')
  for (const key of ['NMTS_ACCOUNT_CI_ENV_ID', 'NMTS_ACCOUNT_CI_SECRET_ID',
    'NMTS_ACCOUNT_CI_SECRET_KEY', 'NMTS_ACCOUNT_CI_SESSION_TOKEN']) {
    check(typeof env[key] === 'string' && env[key].trim().length > 0, 'Temporary CI credentials are unavailable')
  }
  // A temporary session token is mandatory; permanent key pairs are not accepted.
  check(env.NMTS_ACCOUNT_CI_SESSION_TOKEN.length > 20, 'A temporary session token is required')
}

function code(error) {
  return typeof error?.code === 'string' && /^[A-Z][A-Z0-9_]{0,63}$/.test(error.code)
    ? error.code : 'UNSPECIFIED'
}

function missing(error) {
  return ['DATABASE_DOCUMENT_NOT_EXIST', 'DATABASE_DOCUMENT_NOT_FOUND', 'DOCUMENT_NOT_FOUND'].includes(code(error))
}

function row(result) {
  if (result.code) throw result
  return Array.isArray(result.data) ? result.data[0] : result.data
}

function validateId(prefix, id) {
  check(typeof id === 'string' && id.startsWith(prefix), 'Document escaped this workflow prefix')
  check(/^(?:settings|[ni][0-9a-f]{30}|[ua][0-9a-f]{32})$/.test(id.slice(prefix.length)),
    'Unexpected CI document identifier')
}

function manifestPath() {
  return path.join(env.RUNNER_TEMP, 'nmts-account-live-' + env.GITHUB_RUN_ID + '-' + env.GITHUB_RUN_ATTEMPT + '.json')
}

function writeManifest(manifest) {
  fs.writeFileSync(manifestPath(), JSON.stringify(manifest), {mode: 0o600})
}

function readManifest() {
  const file = manifestPath()
  if (!fs.existsSync(file)) return null
  const value = JSON.parse(fs.readFileSync(file, 'utf8'))
  check(value.table === TABLE && value.environment === env.NMTS_ACCOUNT_CI_ENV_ID &&
    value.run === env.GITHUB_RUN_ID && value.attempt === env.GITHUB_RUN_ATTEMPT,
  'Cleanup manifest does not belong to this workflow run')
  const start = 'ci_' + env.GITHUB_RUN_ID + '_' + env.GITHUB_RUN_ATTEMPT + '_'
  check(typeof value.prefix === 'string' && value.prefix.startsWith(start) &&
    /^[0-9a-f]{16}_$/.test(value.prefix.slice(start.length)), 'Unexpected cleanup prefix')
  check(Array.isArray(value.ids) && value.ids.length <= 500, 'Invalid cleanup manifest')
  for (const id of value.ids) validateId(value.prefix, id)
  return value
}

function createDatabase() {
  const sdk = require(require.resolve('@cloudbase/node-sdk', {
    paths: [path.join(__dirname, '../cloudfunctions/nmts-auth')]
  }))
  return sdk.init({
    env: env.NMTS_ACCOUNT_CI_ENV_ID,
    secretId: env.NMTS_ACCOUNT_CI_SECRET_ID,
    secretKey: env.NMTS_ACCOUNT_CI_SECRET_KEY,
    sessionToken: env.NMTS_ACCOUNT_CI_SESSION_TOKEN,
    throwOnCode: true,
    timeout: 15000
  }).database()
}

// Only references for this table and random document prefix are exposed to the
// tested service. Transaction responses remain exactly as the real SDK returns.
function restrictDatabase(db, manifest) {
  const touched = new Set(manifest.ids)
  const record = id => {
    validateId(manifest.prefix, id)
    if (!touched.has(id)) {
      check(touched.size < 500, 'CI document budget exceeded')
      touched.add(id)
      manifest.ids = [...touched]
      // The runner-local cleanup receipt contains synthetic IDs only.
      writeManifest(manifest)
    }
  }
  const query = value => ({
    field: fields => query(value.field(fields)),
    orderBy: (field, direction) => query(value.orderBy(field, direction)),
    skip: count => query(value.skip(count)),
    limit: count => query(value.limit(count)),
    get: () => value.get(),
    count: () => value.count()
  })
  const wrap = database => ({
    command: db.command,
    collection(name) {
      check(name === TABLE, 'Service attempted to access another collection')
      const collection = database.collection(TABLE)
      return {
        doc(id) {
          record(id)
          const reference = collection.doc(id)
          return {get: () => reference.get(), set: data => reference.set(data)}
        },
        where(filter) {
          check(filter && ['user', 'invite', 'audit'].some(kind => filter.kind === manifest.prefix + kind),
            'Query escaped this workflow prefix')
          check(Object.keys(filter).every(key => ['kind', 'available', 'expires'].includes(key)),
            'Unexpected live-test query')
          return query(collection.where(filter))
        }
      }
    },
    runTransaction(callback) {
      return database.runTransaction(transaction => callback(wrap(transaction)))
    }
  })
  return wrap(db)
}

async function cleanup(db, manifest) {
  let removed = 0
  let failed = 0
  // Exact IDs include reads for rolled-back or nonexistent documents. Removing
  // those is harmless; a collection failure must never be treated as missing.
  for (const id of manifest.ids) {
    validateId(manifest.prefix, id)
    try {
      const reference = db.collection(TABLE).doc(id)
      try { await reference.remove() } catch (error) { if (!missing(error)) throw error }
      let remains
      try { remains = row(await reference.get()) } catch (error) { if (!missing(error)) throw error }
      check(!remains, 'Synthetic CI document remains after cleanup')
      removed++
    } catch {
      failed++
    }
  }
  console.log('Live account cleanup: confirmed absent ' + removed + ', unresolved ' + failed)
  if (failed) throw new Error('Cleanup could not confirm every synthetic document was removed')
  fs.rmSync(manifestPath(), {force: true})
}

async function exercise(db, manifest) {
  const prefix = manifest.prefix
  const scoped = restrictDatabase(db, manifest)
  const setupKey = randomBytes(32).toString('base64url')
  const password = randomBytes(24).toString('base64url')
  const newPassword = randomBytes(24).toString('base64url')
  const handle = accounts(scoped, TABLE, prefix)
  const document = id => scoped.collection(TABLE).doc(prefix + id)
  let sequence = 0
  const name = () => 'CI用户' + (++sequence)
  const client = () => {
    let token = '', userId = ''
    return async (action = 'session', body = {}, expected = 200) => {
      let result
      try {
        result = await handle({action, body, device: 'GitHub CI synthetic device',
          sid: digest(token), userId: token.split('.')[0], expected: userId})
      } catch (error) {
        if (Number.isInteger(error.status) && error.status === expected) return {error: true}
        throw error
      }
      check(expected === 200, 'An account operation unexpectedly succeeded')
      // Deliberately do not normalize a {result, errMsg} SDK envelope. Production
      // service callers require this exact shape, so incompatible SDK behavior fails.
      check(result && typeof result.data === 'object', 'SDK transaction return shape differs from account service contract')
      if (result.cookie) token = result.cookie.token
      if (result.data.user) userId = result.data.user.id
      return result.data
    }
  }

  step = 'real transaction result and missing document'
  const absentId = 'u' + randomBytes(16).toString('hex')
  check(!row(await document(absentId).get()), 'Missing document did not return an empty result')
  const seeded = await scoped.runTransaction(async transaction => {
    await transaction.collection(TABLE).doc(prefix + 'settings').set({mode: 'invite', setupHash: digest(setupKey)})
    return 'nmts-ci-seeded'
  })
  check(seeded === 'nmts-ci-seeded', 'SDK wraps transaction callback return values')
  const owner = client()
  const initial = await owner()
  check(initial.setup === true && initial.user === null && initial.mode === 'invite', 'Initial account state differs')
  console.log('PASS real SDK transaction return, missing document and initial account state')

  step = 'one-time owner initialization'
  await owner('setup', {name: name(), password, key: 'invalid'}, 403)
  const ownerName = name()
  const ownerRecord = (await owner('setup', {name: ownerName, password, key: setupKey, remember: true})).user
  check(ownerRecord?.role === 'owner', 'Setup did not create the owner')
  await client()('setup', {name: name(), password, key: setupKey}, 403)
  const settings = row(await document('settings').get())
  check(settings?.owner === ownerRecord.id && !Object.hasOwn(settings, 'setupHash'), 'Setup key was not consumed')
  console.log('PASS one-time owner setup and setup-key consumption')

  step = 'invitation transaction and concurrent final use'
  const a = client(), b = client()
  await a('register', {name: name(), password}, 400)
  const codes = (await owner('generate', {count: 1, uses: 1, days: 2, ttl: 1})).codes
  check(Array.isArray(codes) && codes.length === 1, 'Invitation generation failed')
  const aName = name(), bName = name()
  const results = await Promise.allSettled([
    a('register', {name: aName, password, code: codes[0]}),
    b('register', {name: bName, password, code: codes[0]})
  ])
  const successes = results.map((value, index) => ({value, index})).filter(entry => entry.value.status === 'fulfilled')
  check(successes.length === 1, 'Concurrent invitation use did not produce exactly one registration')
  const loser = results.find(value => value.status === 'rejected')
  check(loser && loser.reason?.status === 400, 'Concurrent final invitation use did not return the expected business rejection')
  const winnerIndex = successes[0].index
  const memberClient = winnerIndex === 0 ? a : b
  const memberName = winnerIndex === 0 ? aName : bName
  const member = successes[0].value.value.user
  check(member?.role === 'user' && member.until > Date.now() + DAY, 'Invitation member privileges or expiry differ')
  const invitation = row(await document('i' + digest(codeOf(codes[0])).slice(0, 30)).get())
  check(invitation?.used === 1 && invitation.available === false, 'Invitation transaction consumed the wrong count')
  console.log('PASS real concurrent invitation consumption and account expiry assignment')

  step = 'role and registration policy changes'
  await memberClient('mode', {mode: 'open'}, 403)
  await owner('mode', {mode: 'open'})
  const other = client(), otherName = name()
  const otherRecord = (await other('register', {name: otherName, password, role: 'admin'})).user
  check(otherRecord?.role === 'user', 'Registration accepted client-supplied privileges')
  await owner('mode', {mode: 'closed'})
  await client()('register', {name: name(), password}, 403)
  await owner('role', {id: member.id, role: 'admin'})
  check((await memberClient()).user === null, 'Role change did not revoke prior sessions')
  await memberClient('login', {name: memberName, password})
  await memberClient('access', {id: ownerRecord.id, disabled: true}, 403)
  await memberClient('audit', {}, 403)
  await owner('role', {id: member.id, role: 'user'})
  check((await memberClient()).user === null, 'Privilege revocation did not clear sessions')
  console.log('PASS real registration modes and administrator boundaries')

  step = 'device sessions, password change and logout'
  const deviceB = client(), deviceC = client()
  await other('login', {name: otherName, password})
  await deviceB('login', {name: otherName, password})
  await deviceC('login', {name: otherName, password})
  check((await other()).user === null, 'Third login did not evict the oldest session')
  const devices = (await deviceC('devices', {id: otherRecord.id})).devices
  check(devices?.length === 2 && devices.every(value => !Object.hasOwn(value, 'hash')), 'Device contract differs')
  await deviceC('disconnect', {id: otherRecord.id, device: devices.find(value => !value.current).id})
  check((await deviceB()).user === null, 'Removed device could still resume')
  await deviceC('password', {previous: password, password: newPassword})
  check((await deviceC()).user === null, 'Password change did not invalidate the current session')
  await deviceC('login', {name: otherName, password}, 400)
  await deviceC('login', {name: otherName, password: newPassword})
  await deviceC('logout')
  check((await deviceC()).user === null, 'Logged-out session could resume')
  console.log('PASS real device limits, removal, password revocation and logout')

  step = 'disabled and expired synthetic accounts'
  await owner('access', {id: otherRecord.id, disabled: true})
  await deviceC('login', {name: otherName, password: newPassword}, 403)
  await owner('access', {id: otherRecord.id, disabled: false})
  await deviceC('login', {name: otherName, password: newPassword})
  const ref = document('u' + otherRecord.id)
  const expired = row(await ref.get())
  delete expired._id
  await ref.set({...expired, until: 1})
  check((await deviceC()).user === null, 'Expired account could resume')
  await deviceC('login', {name: otherName, password: newPassword}, 403)
  const listed = await owner('users')
  check(Array.isArray(listed.items) && listed.items.length === 3, 'Prefixed account listing differs')
  const audit = await owner('audit')
  check(Array.isArray(audit.items) && audit.items.some(value => value.what === '修改密码'), 'Prefixed audit query failed')
  console.log('PASS real disabled/expired accounts and prefixed management queries')
}

async function main() {
  requireRunner()
  const db = createDatabase()
  if (cleanupOnly) {
    step = 'cleanup retry'
    const existing = readManifest()
    if (existing) await cleanup(db, existing)
    else console.log('No unfinished live-test cleanup receipt exists for this run')
    return
  }
  check(!fs.existsSync(manifestPath()), 'An unfinished cleanup receipt already exists')
  const manifest = {
    table: TABLE, environment: env.NMTS_ACCOUNT_CI_ENV_ID,
    run: env.GITHUB_RUN_ID, attempt: env.GITHUB_RUN_ATTEMPT,
    prefix: 'ci_' + env.GITHUB_RUN_ID + '_' + env.GITHUB_RUN_ATTEMPT + '_' + randomBytes(8).toString('hex') + '_',
    ids: []
  }
  writeManifest(manifest)
  try {
    await exercise(db, manifest)
    console.log('PASS live NMTS account service at commit ' + env.GITHUB_SHA)
  } finally {
    await cleanup(db, manifest)
  }
}

main().catch(error => {
  // Never print error.message/stack or assertion objects: SDK errors can contain
  // request details, and synthetic passwords or tokens must remain in memory.
  console.error('Live account integration failed during ' + step + '; code=' + code(error))
  process.exitCode = 1
})
