'use strict'

// A transactional CloudBase-shaped fixture. This file is used only on a GitHub
// hosted runner and never imports SDK credentials or connects to a real database.
const clone = value => value === undefined ? undefined : structuredClone(value)

class Query {
  constructor(db, table, state = {}) { this.db = db; this.table = table; this.state = state }
  with(values) { return new Query(this.db, this.table, {...this.state, ...values}) }
  where(match) { return this.with({match}) }
  field(fields) { return this.with({fields}) }
  orderBy(field, direction) { return this.with({order: [...(this.state.order || []), [field, direction]]}) }
  skip(skip) { return this.with({skip}) }
  limit(limit) { return this.with({limit}) }
  rows() {
    const rows = [...this.db.rows(this.table)].map(([id, row]) => ({...clone(row), _id: id}))
      .filter(row => Object.entries(this.state.match || {}).every(([field, value]) =>
        value && typeof value === 'object' && value.op === 'gt' ? row[field] > value.value : row[field] === value))
    rows.sort((a, b) => {
      for (const [field, direction] of this.state.order || []) {
        if (a[field] === b[field]) continue
        return (a[field] < b[field] ? -1 : 1) * (direction === 'desc' ? -1 : 1)
      }
      return 0
    })
    return rows
  }
  async count() { return {total: this.rows().length} }
  async get() {
    let rows = this.rows().slice(this.state.skip || 0, (this.state.skip || 0) + (this.state.limit ?? Infinity))
    if (this.state.fields) rows = rows.map(row => Object.fromEntries(Object.entries(row)
      .filter(([field]) => field === '_id' || this.state.fields[field])))
    return {data: rows}
  }
  doc(id) {
    const rows = this.db.rows(this.table)
    return {
      get: async () => ({data: rows.has(id) ? [{...clone(rows.get(id)), _id: id}] : []}),
      set: async row => { rows.set(id, clone(row)); return {updated: 1} }
    }
  }
}

class MemoryDb {
  constructor(data = new Map()) { this.data = data; this.tail = Promise.resolve(); this.accessed = new Set() }
  rows(table) {
    this.accessed.add(table)
    if (!this.data.has(table)) this.data.set(table, new Map())
    return this.data.get(table)
  }
  collection(table) { return new Query(this, table) }
  command = {gt: value => ({op: 'gt', value})}
  runTransaction(callback) {
    const result = this.tail.then(async () => {
      const stage = new MemoryDb(clone(this.data))
      const value = await callback(stage)
      this.data = stage.data
      for (const table of stage.accessed) this.accessed.add(table)
      return value
    })
    this.tail = result.catch(() => {})
    return result
  }
}

module.exports = {MemoryDb}
