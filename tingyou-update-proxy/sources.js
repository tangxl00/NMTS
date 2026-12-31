'use strict';
// Public metadata only. Never store admin/session data in the catalog.
const baseline = require('./sources-v1.json');
const branch = 'proxy-stats';
const endpoint = 'https://api.github.com/repos/tangxl00/tingshu/contents/config/sources-v1.json';
const native = new Set(['tingyou','bili','ytysxs','children','qingting','ximalaya_fm']);
const providers = new Map([
  ['xm_rss', { cover:'fdfs.xmcdn.com', audio:'jt.ximalaya.com', feed:id=>'https://www.ximalaya.com/album/'+id+'.xml' }],
  ['lizhi_rss', { cover:'cdn.lizhi.fm', audio:'cdn.lizhi.fm', feed:id=>'https://rss.lizhi.fm/rss/'+id+'.xml' }]
]);
function check(ok, message='配置字段有误', status=400) {
  if (!ok) throw Object.assign(new Error(message), {publicStatus:status});
}
function fields(obj, keys) {
  check(obj && typeof obj==='object' && !Array.isArray(obj) && Object.keys(obj).every(k=>keys.includes(k)));
}
const positive = n => Number.isSafeInteger(n) && n > 0;
const label = s => typeof s==='string' && s.trim() && s.length<=200 && !/[\u0000-\u001f]/.test(s);
function allowed(raw,host) {
  try {
    const u=new URL(raw);
    return typeof raw==='string' && raw.length<=2048 && !u.username && !u.password &&
      u.origin==='https://'+host && u.pathname.length>1;
  } catch { return false; }
}
function validate(config) {
  fields(config,['schema','revision','sources']);
  const {sources}=config;
  check(config.schema===1 && positive(config.revision) && Array.isArray(sources) && sources.length<=32);
  check(Buffer.byteLength(JSON.stringify(config))<=320000,'目录过大');
  const ids = new Set();
  for (const s of sources) {
    const keys=['id','name','enabled','driver','searchOrder','discoverOrder'];
    fields(s, s?.driver==='native' ? keys : keys.concat('provider','categories','books'));
    check(typeof s.id==='string' && !ids.has(s.id) && label(s.name) && s.name.length<=20,'音源名称或标识有误');
    ids.add(s.id);
    check(typeof s.enabled==='boolean' && [s.searchOrder,s.discoverOrder].every(n=>Number.isInteger(n)&&n>=0&&n<=999));
    if (s.driver==='native') { check(native.has(s.id)); continue; }
    const p=providers.get(s.provider);
    check(s.driver==='gateway_v1' && p && (s.id===s.provider || /^gw_[a-z0-9_]{1,28}$/.test(s.id)), '未知音源类型或标识');
    check(s.categories && typeof s.categories==='object' && !Array.isArray(s.categories));
    const cats=Object.entries(s.categories);
    check(cats.length && cats.length<=20 && cats.every(([k,v])=>/^[a-z][a-z0-9_]{0,31}$/.test(k) && !['probe','recommend'].includes(k) && label(v)), '分类不正确');
    check(Array.isArray(s.books) && s.books.length>0, '请至少添加一个专辑');
    const books = new Set();
    for (const b of s.books) {
      fields(b,['title','teller','id','count','cover','category','reverse']);
      check(positive(b.id) && !books.has(b.id),'专辑号重复或无效');
      books.add(b.id);
      check(label(b.title) && label(b.teller) && positive(b.count) && typeof b.reverse==='boolean' &&
        typeof b.category==='string' && Object.hasOwn(s.categories,b.category) && allowed(b.cover,p.cover),'专辑信息、分类或封面域名有误');
    }
  }
  check(sources.some(s=>s.enabled),'请保留至少一个可用音源');
  return config;
}
function parseTracks(xml,provider,reverse) {
  const { XMLParser }=require('fast-xml-parser');
  check(!/<!DOCTYPE|<!ENTITY/i.test(xml),'无效订阅',502);
  const data=new XMLParser({ignoreAttributes:false,parseTagValue:false,parseAttributeValue:false,
    processEntities:false,htmlEntities:false,isArray:(_,path)=>path==='rss.channel.item'}).parse(xml);
  const decode=v=>typeof v==='string'?v.replace(/&(amp|lt|gt|quot|apos|#\d+|#x[a-f0-9]+);/gi,(_,k)=>{
    if (k.startsWith('#')) return String.fromCodePoint(k[1]==='x'?parseInt(k.slice(2),16):Number(k.slice(1)));
    return {amp:'&',lt:'<',gt:'>',quot:'"',apos:"'"}[k];
  }).trim():'';
  const rows=data?.rss?.channel?.item;
  check(Array.isArray(rows)&&rows.length<=12000,'无效订阅',502);
  const seen=new Set(), tracks=[];
  for(const row of reverse?rows.reverse():rows) {
    const url=decode(row?.enclosure?.['@_url']);
    if(!allowed(url,providers.get(provider).audio)) continue;
    const guid=decode(row.guid?.['#text']??row.guid)||new URL(url).pathname;
    let id=0n;
    for(const byte of Buffer.from(guid)) id=(id*31n+BigInt(byte))&0x1fffffffffffffn;
    const chapterId=Number(id);
    if(seen.has(chapterId))continue;
    seen.add(chapterId);
    const parts=decode(row['itunes:duration']).split(':');
    const durationSec=parts.length<=3&&parts.every(n=>/^\d{1,7}$/.test(n))?parts.reduce((a,n)=>60*a+Number(n),0):0;
    tracks.push({chapterId,title:decode(row.title)||'第'+(tracks.length+1)+'集',durationSec:durationSec||null,url});
  }
  check(tracks.length>0,'没有公开章节',502);
  return tracks;
}
async function download(url) {
  const res=await fetch(url,{redirect:'error',signal:AbortSignal.timeout(7500)});
  check(res.ok,'订阅暂不可用',502);
  const chunks=[]; let n=0;
  for await(const chunk of res.body) {
    n+=chunk.length;
    check(n<=8*1024*1024,'订阅过大',502);
    chunks.push(chunk);
  }
  return Buffer.concat(chunks).toString('utf8');
}

function service(github, fetchXML=download) {
  let cache, loading;
  const pending=new Map(), recent=new Map();
  async function read() {
    try {
      const file=await github('GET',endpoint+'?ref='+branch);
      const state=JSON.parse(Buffer.from(file.content,'base64').toString('utf8'));
      return {current:validate(state.current),previous:state.previous&&validate(state.previous),sha:file.sha};
    } catch(e) {
      if(e.status!==404)throw e;
      return {current:validate(baseline),previous:null};
    }
  }
  async function current() {
    if(cache && cache.until>Date.now())return cache.value;
    if(!loading)loading=read().then(({current:c})=>{
      if(!cache||cache.value.revision<=c.revision)cache={value:c,until:Date.now()+60000};
      return cache.value;
    }).catch(error=>{if(cache)return cache.value;throw error}).finally(()=>{loading=null});
    return loading;
  }
  async function admin(body) {
    const {current:old,previous,sha}=await read();
    if(!body)return {current:old,canRollback:!!previous};
    check(body.revision===old.revision,'版本已变化，请重新加载',409);
    const sources=body.rollback?previous?.sources:body.sources;
    const next=validate({schema:1,revision:old.revision+1,sources});
    for(const row of next.sources) {
      const before=old.sources.find(s=>s.id===row.id);
      if(before)check(row.provider===before.provider,'请为不同平台使用新标识');
    }
    try {
      await github('PUT',endpoint,{branch,sha,message:'Update public source catalog r'+next.revision,
        content:Buffer.from(JSON.stringify({current:next,previous:old})).toString('base64')});
    } catch(e) {
      if([409,422].includes(e.status))check(false,'版本冲突，请重新加载',409);
      throw e;
    }
    cache={value:next,until:Date.now()+60000};
    return {current:next,canRollback:true};
  }
  async function tracks(s,b) {
    const p=providers.get(s.provider);
    const key=[s.provider,b.id,b.reverse].join(':');
    const hit=recent.get(key);
    if(hit?.until>Date.now())return hit.value;
    if(pending.has(key))return pending.get(key);
    check(pending.size<4,'请稍后重试',429);
    const job=fetchXML(p.feed(b.id)).then(xml=>parseTracks(xml,s.provider,b.reverse)).then(value=>{
      if(recent.size>=6)recent.delete(recent.keys().next().value);
      recent.set(key,{value,until:Date.now()+180000});
      return value;
    }).finally(()=>pending.delete(key));
    pending.set(key,job);
    return job;
  }
  async function content({source,op,q='',category='recommend',albumId,chapterId}) {
    const config=await current();
    const s=config.sources.find(s=>s.id===source && s.enabled && s.driver==='gateway_v1');
    check(s,'音源已下架',410);
    if(op==='categories')return {categories:s.categories};
    if(op==='probe') {
      await tracks(s,s.books.reduce((a,b)=>a.count<b.count?a:b));
      return {available:true};
    }
    if(op==='search'||op==='browse') {
      const query=q.toLowerCase().trim();
      check(query.length<=256);
      return {items:s.books.filter(b=>op==='search'?
        [b.title,b.teller].some(v=>v.toLowerCase().includes(query)):category==='recommend'||b.category===category)};
    }
    const book=s.books.find(b=>b.id===Number(albumId));
    check(book,'未收录专辑',404);
    if(op==='album')return {book};
    check(['tracks','chapters','play'].includes(op));
    const list=await tracks(s,book);
    if(op==='tracks')return {tracks:list};
    if(op==='chapters')return {items:list.map(({url,...rest})=>rest)};
    const track=list.find(t=>t.chapterId===Number(chapterId));
    check(track,'章节已更新',404);
    return {url:track.url};
  }
  return {current,admin,content};
}

function handler(api,verifyAdmin,origin) {
  return async (req,res)=>{
    const [path,query]=req.url.split('?');
    const priv=path==='/v1/admin/sources';
    const send=(code,data)=> {
      res.writeHead(code,{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store',
        'Access-Control-Allow-Origin':priv?origin:'*','Access-Control-Allow-Methods':priv?'GET, POST, OPTIONS':'GET, OPTIONS',
        'Access-Control-Allow-Headers':'Authorization, Content-Type'});
      res.end(JSON.stringify(data));
    };
    try {
      if(req.method==='OPTIONS')return send(204);
      if(priv) {
        const code=await verifyAdmin(req.headers.authorization);
        if(code!==200)return send(code,{error:'需要管理员权限'});
        if(req.method==='GET')return send(200,await api.admin());
        check(req.method==='POST'&&req.headers['content-type']?.startsWith('application/json'));
        const chunks=[];let n=0;
        for await(const c of req){ n+=c.length; check(n<350000,'请求过大',413);chunks.push(c); }
        let body;
        try{body=JSON.parse(Buffer.concat(chunks).toString('utf8'))}catch{check(false)}
        check(body&&typeof body==='object');
        return send(200,await api.admin(body));
      }
      if(req.method==='GET'&&path==='/v1/sources')return send(200,await api.current());
      if(req.method==='GET'&&path==='/v1/content')return send(200,await api.content(Object.fromEntries(new URLSearchParams(query))));
      return send(404,{error:'未知接口'});
    } catch(e) {
      return send(e.publicStatus||503,{error:e.publicStatus?e.message:'音源服务暂不可用'});
    }
  };
}
module.exports={service,handler,validate,parseTracks};
