'use strict';
const {test}=require('node:test'),assert=require('node:assert/strict'),vm=require('node:vm'),fs=require('node:fs'),path=require('node:path');
const root=path.join(__dirname,'..'),read=n=>fs.readFileSync(path.join(root,n),'utf8');
test('manifest icons and all app pages register the service worker',()=>{
 const m=JSON.parse(read('manifest.webmanifest'));
 assert.equal(m.display,'standalone'); assert.equal(m.scope,'/'); assert.equal(m.start_url,'/');
 for(const n of [192,512]){const icon=m.icons.find(i=>i.sizes===n+'x'+n);assert.ok(icon);const bytes=fs.readFileSync(path.join(root,icon.src));assert.equal(bytes.readUInt32BE(16),n);assert.equal(bytes.readUInt32BE(20),n)}
 for(const p of ['index.html','accounts.html','menu.html','pickup.html']){assert.match(read(p),/href="\/manifest.webmanifest"/);assert.match(read(p),/src="\/pwa.js"/);assert.match(read(p),/apple-touch-icon/)}
});
test('service worker protects account data, handles deep links offline, and bypasses APIs and writes',async()=>{
 const handlers={},added=[],deleted=[];let connected=true,skip=false,claim=false;
 const cache={addAll:async a=>added.push(...a),match:async p=>p===' /offline.html'.trim()?'offline':undefined};
 vm.runInNewContext(read('sw.js'),{URL,Response,self:{location:{origin:'https://www.parteatout.com'},addEventListener:(k,v)=>handlers[k]=v,skipWaiting:()=>{skip=true},clients:{claim:()=>{claim=true}}},caches:{open:async()=>cache,keys:async()=>['parteatout-shell-v2','another-app'],delete:async k=>deleted.push(k)},fetch:async()=>{if(!connected)throw Error('offline');return 'network'}});
 let p;handlers.install({waitUntil:v=>p=v});await p;assert.ok(skip);assert.ok(added.includes('/offline.html'));assert.ok(!added.includes('/accounts.html'));
 handlers.activate({waitUntil:v=>p=v});await p;assert.ok(claim);assert.deepEqual(deleted,['parteatout-shell-v2']);
 function request(url,method='GET',mode='navigate'){let response;handlers.fetch({request:{url:'https://www.parteatout.com'+url,method,mode},respondWith:v=>response=v});return response}
 for(const page of ['/','/accounts.html?role=restaurant','/pickup.html?restaurant=123','/menu.html?restaurant=123'])assert.equal(await request(page),'network');
 connected=false;
 for(const page of ['/','/accounts.html?role=restaurant','/pickup.html?restaurant=123','/menu.html?restaurant=123'])assert.equal(await request(page),'offline');
 for(const url of ['/api/billing-status','/api/create-checkout-session','/private-data'])assert.equal(request(url),undefined);
 assert.equal(request('/accounts.html','POST'),undefined);
});
function simulate(ua,standalone=false){
 const listeners={},elements=[],alerts=[];let registered,observer;
 const navigator={userAgent:ua,platform:'',maxTouchPoints:0,onLine:true,standalone,serviceWorker:{register:async v=>registered=v}};
 const document={documentElement:{lang:'en'},createElement:()=>({style:{},setAttribute(){}}),body:{append:b=>elements.push(b),prepend:b=>elements.unshift(b)}};
 const window={matchMedia:()=>({matches:standalone}),addEventListener:(k,v)=>listeners[k]=v,alert:v=>alerts.push(v)};
 vm.runInNewContext(read('pwa.js'),{navigator,document,window,MutationObserver:class{constructor(f){observer=f}observe(){}},console});
 return {navigator,document,button:elements[1],banner:elements[0],listeners,alerts,registered,observer};
}
test('desktop and Android Chrome native install, language, offline notice and installed state',async()=>{
 for(const ua of ['Chrome Windows','Chrome Android']){const s=simulate(ua);assert.equal(s.registered,'/sw.js');assert.ok(s.button.hidden);let prompted=false,prevented=false;s.listeners.beforeinstallprompt({preventDefault(){prevented=true},prompt:async()=>{prompted=true},userChoice:Promise.resolve({outcome:'accepted'})});assert.ok(prevented);assert.equal(s.button.hidden,false);await s.button.onclick();assert.ok(prompted);assert.ok(s.button.hidden);s.document.documentElement.lang='es';s.observer();assert.match(s.button.textContent,/Instalar/);s.navigator.onLine=false;s.listeners.offline();assert.equal(s.banner.hidden,false);assert.match(s.banner.textContent,/Sin conexión/);s.navigator.onLine=true;s.listeners.online();assert.ok(s.banner.hidden);s.listeners.appinstalled();assert.ok(s.button.hidden)}
});
test('iOS manual installation and installed standalone detection',async()=>{
 const s=simulate('iPhone Safari');assert.equal(s.button.hidden,false);await s.button.onclick();assert.match(s.alerts[0],/Add to Home Screen/);assert.ok(simulate('iPhone Safari',true).button.hidden);
});
test('founding publication accepts deployed service role alias and rejects unauthorized requests',async()=>{
 const endpoint=require('../api/founding-publish');const owner='00000000-0000-4000-8000-000000000001',special='00000000-0000-4000-8000-000000000002';const old={...process.env},original=global.fetch;let calls=[];
 function res(){return{code:200,setHeader(){},status(n){this.code=n;return this},end(){return this},json(v){this.body=v;return this}}}
 try{delete process.env.SUPABASE_SECRET_KEY;process.env.SUPABASE_SERVICE_ROLE_KEY='eyJ-test';process.env.SUPABASE_URL='https://xceamvdvjnutaovqpsbr.supabase.co';global.fetch=async (url,o)=>{calls.push({url,o});return {ok:true,json:async()=>url.includes('/auth/')?{id:owner}:'2027-01-13T00:00:00Z'}};
 const a=res();await endpoint({method:'POST',headers:{}},a);assert.equal(a.code,401);assert.equal(calls.length,0);
 const bad=res();await endpoint({method:'POST',headers:{authorization:'Bearer test'},body:{special_id:'bad'}},bad);assert.equal(bad.code,400);
 const ok=res();await endpoint({method:'POST',headers:{authorization:'Bearer test'},body:{special_id:special}},ok);assert.equal(ok.code,200);assert.match(ok.body.published_until,/2027/);assert.equal(calls.at(-1).o.headers.Authorization,'Bearer eyJ-test');assert.deepEqual(JSON.parse(calls.at(-1).o.body),{p_user:owner,p_special:special})
 }finally{global.fetch=original;for(const k of ['SUPABASE_SECRET_KEY','SUPABASE_SERVICE_ROLE_KEY','SUPABASE_URL']){if(old[k]===undefined)delete process.env[k];else process.env[k]=old[k]}} 
});
