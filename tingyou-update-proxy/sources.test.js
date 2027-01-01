'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { service, validate, parseTracks } = require('./sources');
const baseline = require('./sources-v1.json');
process.env.NMTS_AUTH_ENV_ID = 'nmts-fixture-env';
const { verify } = require('./verify');
const { createHash } = require('node:crypto');
const xml = '<rss><channel><item><title>第一章</title><guid>1</guid><enclosure url="https://jt.ximalaya.com/1?a=1&amp;b=2"/></item></channel></rss>';

// 单源 baseline（v2：仅 ximalaya_fm native）。gateway_v1 链路用合成 xm_rss 行覆盖。
const gwRow = {
  id: 'gw_new', name: '新书单', driver: 'gateway_v1', enabled: true,
  searchOrder: 9, discoverOrder: 9, provider: 'xm_rss', categories: { novel: '小说' },
  books: [{ title: '测试专辑', teller: '测试主播', id: 1, count: 3,
    cover: 'https://fdfs.xmcdn.com/1.jpg', category: 'novel', reverse: false }]
};

test('versioned writes, custom books, disabled source, optimistic lock and rollback', async () => {
  let state;
  const github = async (method, endpoint, payload) => {
    assert.match(endpoint,/\/contents\/config\/sources-v1.json/);
    if (method === 'GET') {
      if (!state) throw Object.assign(Error(), {status:404});
      return state;
    }
    assert.equal(payload.sha,state?.sha);
    assert.equal(payload.branch,'proxy-stats');
    state = {content:payload.content,sha:'abc'};
  };
  const api = service(github, async () => xml);
  const {current} = await api.admin();
  assert.deepEqual(current, baseline);
  const sources = [...structuredClone(current.sources), structuredClone(gwRow)];
  await api.admin({revision:2,sources});
  await assert.rejects(api.admin({revision:2,sources}), {publicStatus:409});
  const opts = {source:'gw_new',albumId:gwRow.books[0].id};
  const content = op => api.content({...opts,op});
  assert.ok((await content('search')).items.length);
  assert.ok((await content('browse')).items.length);
  assert.ok((await content('categories')).categories);
  assert.equal((await content('album')).book.id,opts.albumId);
  assert.ok((await content('probe')).available);
  assert.equal((await content('chapters')).items[0].chapterId,49);
  assert.equal((await api.content({...opts,op:'play',chapterId:49})).url,'https://jt.ximalaya.com/1?a=1&b=2');
  await assert.rejects(api.content({...opts,op:'tracks',source:'xm_rss'}),{publicStatus:410});
  const back = await api.admin({revision:3,rollback:true});
  assert.equal(back.current.revision,4);
  assert.deepEqual(back.current.sources,baseline.sources);
  await assert.rejects(content('tracks'),{publicStatus:410});
  assert.equal((await service(github).current()).revision,4);
  await assert.rejects(service(async()=>{throw Error()}).current());
});
test('invalid host, malformed or empty configuration and XML rejected',()=>{
  for(const alter of [rows=>rows.forEach(row=>row.enabled=false),rows=>rows.push(rows[0]),
    rows=>rows[0].script='invalid']) {
    const config = structuredClone(baseline);
    alter(config.sources);
    assert.throws(()=>validate(config));
  }
  const badCover = structuredClone(baseline);
  const gw = structuredClone(gwRow);
  gw.books[0].cover = 'https://fake.example/1';
  badCover.sources.push(gw);
  assert.throws(()=>validate(badCover));
  assert.throws(()=>parseTracks('<!DOCTYPE rss>'+xml,'xm_rss',false));
  assert.throws(()=>parseTracks(xml,'lizhi_rss',false));
});
test('only configured CloudBase administrator can edit', async () => {
  process.env.SOURCE_ADMIN_SHA256 = createHash('sha256').update('fixture-admin').digest('hex');
  const check = (sub,scope) => verify('Bearer fixture',async()=>({ok:true,json:async()=>({
    sub,scope,client_id:'nmts-fixture-env'
  })}),true);
  assert.equal(await verify(undefined),401);
  assert.equal(await check('anon','anonymous'),403);
  assert.equal(await check('user','user'),403);
  assert.equal(await check('fixture-admin','user'),200);
  delete process.env.SOURCE_ADMIN_SHA256;
});
