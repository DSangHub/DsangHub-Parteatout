'use strict';
const crypto=require('node:crypto');
const PLAN={single:{amount:495,mode:'payment',label:'Parteatout single special – 7 days',priceEnv:'STRIPE_PRICE_SINGLE'},monthly_five:{amount:1495,mode:'subscription',label:'Parteatout five specials per month',priceEnv:'STRIPE_PRICE_MONTHLY_FIVE'},monthly_unlimited:{amount:2995,mode:'subscription',label:'Parteatout unlimited specials per month',priceEnv:'STRIPE_PRICE_MONTHLY_UNLIMITED'}};
const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const base='https://xceamvdvjnutaovqpsbr.supabase.co',pub='sb_publishable_uE5aJ-o74jGRS983ND15pg_2xxLVEzw',origin='https://www.parteatout.com',account='acct_1CUeLLAHVk4mmSUG';
class HttpError extends Error{constructor(status,message){super(message);this.status=status}}
function mode(){const m=process.env.PARTEATOUT_STRIPE_MODE,k=process.env.STRIPE_SECRET_KEY||'';if(!['live','test'].includes(m)||!new RegExp('^[rs]k_'+m+'_').test(k))throw new HttpError(503,'Stripe mode or key not configured');return m==='live'}
function serverConfig(){const key=process.env.SUPABASE_SECRET_KEY||process.env.SUPABASE_SERVICE_ROLE_KEY;if(!key||process.env.SUPABASE_URL?.replace(/\/$/,'')!==base)throw new HttpError(503,'Server database configuration missing');return {apikey:key,...(key.startsWith('eyJ')?{Authorization:'Bearer '+key}:{}),'Content-Type':'application/json'}}
function checkoutConfig(){
 const activation=process.env.PARTEATOUT_PAYMENTS_ENABLED==='true';
 const keyMode=/^[rs]k_(test|live)_/.exec(process.env.STRIPE_SECRET_KEY||'')?.[1]||null;
 let modeValue=null,database=false;
 try{modeValue=mode()?'live':'test'}catch{}
 try{serverConfig();database=true}catch{}
 const webhook=['STRIPE_WEBHOOK_SECRET','STRIPE_THIN_WEBHOOK_SECRET','STRIPE_SNAPSHOT_WEBHOOK_SECRET'].some(n=>/^whsec_.+/.test(process.env[n]||''));
 return {enabled:activation&&!!modeValue&&database&&webhook,mode:modeValue,checks:{activation,modeMatchesKey:!!modeValue,database,webhook},keyMode};
}
function requireCheckoutConfig(){const c=checkoutConfig();if(!c.enabled)throw new HttpError(503,'Paid checkout is not enabled or configuration is incomplete');return c.mode==='live'}
async function responseJson(r){try{return await r.json()}catch{return {}}}
async function rpc(name,data){const r=await fetch(base+'/rest/v1/rpc/'+name,{method:'POST',headers:serverConfig(),body:JSON.stringify(data),signal:AbortSignal.timeout(12000)});const v=await responseJson(r);if(!r.ok){if(v.code==='P0001')throw new HttpError(409,v.message);throw new HttpError(502,'Billing database unavailable')}return v}
async function dbRead(path){const r=await fetch(base+'/rest/v1/'+path,{headers:serverConfig(),signal:AbortSignal.timeout(12000)});if(!r.ok)throw new HttpError(502,'Billing database unavailable');return r.json()}
async function user(req){const authorization=req.headers.authorization;if(typeof authorization!=='string'||!authorization.startsWith('Bearer '))throw new HttpError(401,'Sign in required');const r=await fetch(base+'/auth/v1/user',{headers:{apikey:pub,Authorization:authorization},signal:AbortSignal.timeout(10000)});if(!r.ok)throw new HttpError(401,'Sign in required');const u=await r.json();if(!UUID.test(u.id))throw new HttpError(401,'Sign in required');return u}
function parse(req){try{return typeof req.body==='string'?JSON.parse(req.body):req.body||{}}catch{throw new HttpError(400,'Invalid request')}}
async function stripe(path,params,idempotency){const r=await fetch('https://api.stripe.com/v1/'+path,{method:params?'POST':'GET',headers:{Authorization:'Bearer '+process.env.STRIPE_SECRET_KEY,'Stripe-Version':'2026-11-18.endive',...(params?{'Content-Type':'application/x-www-form-urlencoded'}:{}),...(idempotency?{'Idempotency-Key':idempotency}:{})},...(params?{body:params}:{}),signal:AbortSignal.timeout(12000)});const v=await responseJson(r);if(!r.ok){const e=new HttpError(502,'Stripe request unavailable');e.stripeStatus=r.status;throw e}return v}
function id(v){return typeof v==='string'?v:v?.id}
function timestamp(seconds){if(!Number.isFinite(seconds)||seconds<=0)throw new Error('Invalid Stripe period');return new Date(seconds*1000).toISOString()}
function assertObjectMode(o,live){if(o.livemode!==live)throw new HttpError(400,'Stripe mode mismatch')}
function sendError(res,e){return res.status(e instanceof HttpError?e.status:500).json({error:e instanceof HttpError?e.message:'Request failed'})}
function verify(raw,header,secrets,now=Date.now()/1000){const parts=String(header||'').split(',').map(s=>s.trim()),ts=parts.find(s=>s.startsWith('t='))?.slice(2);if(!/^\d+$/.test(ts||'')||Math.abs(now-Number(ts))>300)return false;return secrets.filter(Boolean).some(secret=>{const expected=crypto.createHmac('sha256',secret).update(ts+'.').update(raw).digest();return parts.filter(s=>/^v1=[a-f0-9]{64}$/i.test(s)).some(s=>crypto.timingSafeEqual(expected,Buffer.from(s.slice(3),'hex')))})}
async function rawBody(req){const chunks=[];let size=0;for await(const chunk of req){const b=Buffer.from(chunk);size+=b.length;if(size>1048576)throw new HttpError(413,'Webhook too large');chunks.push(b)}if(chunks.length)return Buffer.concat(chunks);if(Buffer.isBuffer(req.body))return req.body;if(typeof req.body==='string')return Buffer.from(req.body);throw new HttpError(400,'Raw webhook body required')}
async function accountCheck(live){if(live){const a=await stripe('account');if(a.id!==account)throw new HttpError(503,'Stripe account mismatch')}}
function metadata(m){return m?.app==='parteatout'&&UUID.test(m.checkout_id)&&Object.hasOwn(PLAN,m.plan)?{checkout_id:m.checkout_id,plan:m.plan}:null}
module.exports={PLAN,UUID,origin,HttpError,mode,serverConfig,checkoutConfig,requireCheckoutConfig,rpc,dbRead,user,parse,stripe,id,timestamp,assertObjectMode,sendError,verify,rawBody,accountCheck,metadata};