'use strict'

const {createHandler} = require('./transport.cjs')
let handler

// Event functions use short-lived platform credentials only in this process.
// Lazy loading keeps the transport testable without installing the SDK locally.
exports.main = async event => {
  if (!handler) {
    const cloud = require('@cloudbase/node-sdk')
    const db = cloud.init({env: cloud.SYMBOL_CURRENT_ENV, throwOnCode: true}).database()
    handler = createHandler({
      db,
      setupHash: process.env.NMTS_ACCOUNT_SETUP_HASH,
      allowedOrigins: (process.env.NMTS_ACCOUNT_ALLOWED_ORIGINS || '').split(',').filter(Boolean),
      deployment: process.env.NMTS_ACCOUNT_DEPLOY_SHA || ''
    })
  }
  return handler(event)
}
