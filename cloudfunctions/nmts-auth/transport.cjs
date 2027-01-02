'use strict'

// NMTS transport for the account service adapted from
// tangxl00/SXYD@31f953611a29c5a6b2797e6cf7a3a645801487d2.
const {accounts} = require('./service.cjs')
const {digest, reject} = require('./rules.cjs')
const TABLE = 'nmts_accounts'
const COOKIE = '__Secure-nmts_sid'
const COOKIE_PATH = '/nmts/accounts/'
const ACTIONS = new Set(['session', 'setup', 'register', 'login', 'logout',
  'password', 'devices', 'disconnect', 'overview', 'users', 'invites', 'audit',
  'mode', 'generate', 'revoke', 'role', 'access', 'expiry'])

function response(headers, statusCode, data) {
  return {isBase64Encoded: false, statusCode, headers, body: JSON.stringify(data)}
}

// Never replace an existing settings document: initialized ownership and pending
// setup keys survive redeployment. The first setup digest is provided out of band.
async function ensureSettings(db, setupHash) {
  return db.runTransaction(async tx => {
    const ref = tx.collection(TABLE).doc('settings')
    const result = await ref.get()
    if (result.code) throw result
    const settings = Array.isArray(result.data) ? result.data[0] : result.data
    if (settings) {
      if (!settings.owner && !/^[0-9a-f]{64}$/.test(settings.setupHash || ''))
        reject(503, '账号服务尚未配置')
      return
    }
    if (typeof setupHash !== 'string' || !/^[0-9a-f]{64}$/.test(setupHash))
      reject(503, '账号服务尚未配置')
    await ref.set({mode: 'invite', setupHash})
  })
}

function createHandler({db, setupHash, allowedOrigins = [], deployment = '', now = Date.now, log = console.error}) {
  const origins = new Set(allowedOrigins.map(value => {
    const url = new URL(value)
    if (url.protocol !== 'https:' || url.origin !== value) throw Error('Invalid account origin')
    return value
  }))
  const handle = accounts(db, TABLE)
  const attempts = new Map()
  let ready

  function throttle(event) {
    const ip = event.requestContext?.identity?.sourceIp || event.requestContext?.sourceIp || 'gateway'
    const time = now()
    for (const [key, value] of attempts) if (value.until <= time) attempts.delete(key)
    // Gateway per-client limits are primary. Keep this per-instance burst map bounded.
    if (attempts.size >= 4096 && !attempts.has(ip)) reject(429, '操作过于频繁，请稍后再试')
    const bucket = attempts.get(ip) || {count: 0, until: time + 60000}
    attempts.set(ip, bucket)
    if (++bucket.count > 30) reject(429, '操作过于频繁，请稍后再试')
  }

  return async event => {
    const headers = {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store',
      'X-Content-Type-Options': 'nosniff',
      'Vary': 'Origin'
    }
    try {
      const h = Object.fromEntries(Object.entries(event.headers || {})
        .filter(([, value]) => typeof value === 'string')
        .map(([key, value]) => [key.toLowerCase(), value]))
      if (h.origin) {
        if (!origins.has(h.origin)) reject(403, '请从牛马听书客户端访问')
        headers['Access-Control-Allow-Origin'] = h.origin
        headers['Access-Control-Allow-Credentials'] = 'true'
      }
      const method = event.httpMethod
      // Gateways may preserve the complete path or strip the /nmts prefix.
      const action = /^(?:\/nmts)?\/accounts\/([a-z]+)$/.exec(event.path || '')?.[1]
      if (method === 'GET' && /^(?:\/nmts)?\/accounts\/health$/.test(event.path || ''))
        return response(headers, 200, {ok: true, service: 'nmts-auth', deployment: /^[0-9a-f]{40}$/.test(deployment) ? deployment : null})
      if (!action || !ACTIONS.has(action)) reject(404, '未知操作')
      if (method === 'OPTIONS') {
        if (!h.origin) reject(403, '请从牛马听书客户端访问')
        headers['Access-Control-Allow-Methods'] = 'GET, POST, OPTIONS'
        headers['Access-Control-Allow-Headers'] = 'Content-Type, X-NMTS, X-NMTS-Account'
        headers['Access-Control-Max-Age'] = '600'
        return response(headers, 200, {})
      }
      if (h['x-nmts'] !== '1') reject(403, '请从牛马听书客户端访问')
      if (action === 'session' ? method !== 'GET' :
        method !== 'POST' || !/^application\/json(?:\s*;|$)/i.test(h['content-type'] || ''))
        reject(405, '请求类型有误')
      let body = {}
      if (action !== 'session') {
        if (typeof event.body !== 'string' || event.body.length > 12000) reject(413, '请求过大')
        const raw = Buffer.from(event.body, event.isBase64Encoded === true ? 'base64' : 'utf8')
        if (raw.length > 8192) reject(413, '请求过大')
        try { body = JSON.parse(raw.toString('utf8')) } catch { reject(400, '请求格式有误') }
        if (!body || typeof body !== 'object' || Array.isArray(body)) reject(400, '请求格式有误')
      }
      if (['login', 'setup', 'register', 'password'].includes(action)) throttle(event)
      if (!ready) ready = ensureSettings(db, setupHash).catch(error => { ready = undefined; throw error })
      await ready
      const value = (h.cookie || '').split(/;\s*/).find(s => s.startsWith(COOKIE + '='))?.slice(COOKIE.length + 1) || ''
      const agent = h['user-agent'] || ''
      const device = /android/i.test(agent) ? 'Android' : /iPhone|iPad|nmts-ios/i.test(agent) ? 'iOS' : '客户端'
      const result = await handle({action, body, device, sid: digest(value),
        userId: value.split('.')[0], expected: h['x-nmts-account']})
      if (result.cookie) {
        const {token, seconds} = result.cookie
        headers['Set-Cookie'] = COOKIE + '=' + token + '; Path=' + COOKIE_PATH +
          '; HttpOnly; Secure; SameSite=Strict' + (seconds === null ? '' : '; Max-Age=' + seconds)
      }
      return response(headers, 200, result.data)
    } catch (error) {
      if (Number.isInteger(error.status) && error.status >= 400 && error.status < 500 && !error.code)
        return response(headers, error.status, {error: error.message})
      // Never serialize database errors, request metadata, passwords or tokens.
      log('nmts-auth', String(error.code || error.name || 'unknown').slice(0, 60).replace(/[^\w.-]/g, ''))
      return response(headers, 503, {error: '账号服务暂时不可用，请稍后重试'})
    }
  }
}

module.exports = {createHandler, ensureSettings, TABLE, COOKIE, COOKIE_PATH}
