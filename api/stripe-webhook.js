'use strict';
const b=require('../lib/parteatout-billing');
const checkoutTypes=['checkout.session.completed','checkout.session.async_payment_succeeded','checkout.session.async_payment_failed','checkout.session.expired'];
const invoiceTypes=['invoice.paid','invoice.payment_failed'];
const subscriptionTypes=['customer.subscription.created','customer.subscription.updated','customer.subscription.deleted','customer.subscription.paused','customer.subscription.resumed'];
const riskTypes=['charge.refunded','charge.dispute.created','radar.early_fraud_warning.created'];
const types=new Set([...checkoutTypes,...invoiceTypes,...subscriptionTypes,...riskTypes]);
const enc=encodeURIComponent;
function sourceId(event){return event.related_object?.id||event.data?.object?.id}
async function stripeObject(resource,id,live){if(!id||!/^[_a-zA-Z0-9]+$/.test(id))throw new b.HttpError(400,'Stripe object missing');const o=await b.stripe(resource+'/'+enc(id));b.assertObjectMode(o,live);return o}
async function subscriptionMap(s){const m=b.metadata(s.metadata);if(m)return m;const rows=await b.dbRead('parteatout_billing_checkouts?stripe_subscription_id=eq.'+enc(s.id)+'&select=id,plan_id&limit=1');return rows[0]?{checkout_id:rows[0].id,plan:rows[0].plan_id}:null}
const subscriptionID=i=>b.id(i.parent?.subscription_details?.subscription||i.subscription);
async function paymentEvidence(pi,live){const p=await b.stripe('payment_intents/'+enc(pi)+'?expand%5B%5D=latest_charge');b.assertObjectMode(p,live);if(p.status!=='succeeded'||p.currency!=='usd'||!p.latest_charge)throw Error('Payment is not settled');let c=p.latest_charge;if(typeof c==='string')c=await stripeObject('charges',c,live);return {id:p.id,amount:p.amount_received,created:c.created,risk:!!c.disputed||Number(c.amount_refunded)>0}}
async function invoicePayload(invoice,live){const sid=subscriptionID(invoice);if(!sid)return null;const sub=await stripeObject('subscriptions',sid,live),m=await subscriptionMap(sub);if(!m)return null;const mapping={...m,subscription_id:sid,customer_id:b.id(sub.customer),subscription_state:sub.status};if(invoice.status!=='paid')return {action:'subscription',...mapping};
const plan=b.PLAN[m.plan];if(!plan||plan.mode!=='subscription'||invoice.currency!=='usd'||invoice.amount_paid!==plan.amount||!['subscription_create','subscription_cycle'].includes(invoice.billing_reason))throw Error('Invoice amount or billing reason needs review');
const lines=invoice.lines;if(!lines||lines.has_more||lines.data.length!==1)throw Error('Unexpected invoice lines');
const line=lines.data[0],period=line.period;if(!period||line.amount!==plan.amount||line.parent?.subscription_item_details?.proration)throw Error('Invoice period or amount needs review');
let ids=[];if(invoice.payment_intent)ids.push(b.id(invoice.payment_intent));else{const payments=await b.stripe('invoice_payments?invoice='+enc(invoice.id)+'&limit=100');if(payments.has_more)throw Error('Too many invoice payments');ids=payments.data.filter(x=>x.status==='paid'&&x.payment?.type==='payment_intent').map(x=>b.id(x.payment.payment_intent)).filter(Boolean)}
ids=[...new Set(ids)];const evidence=await Promise.all(ids.map(pi=>paymentEvidence(pi,live)));if(evidence.reduce((sum,p)=>sum+p.amount,0)!==plan.amount)throw Error('Invoice payment evidence does not match');
return {action:'paid',...mapping,reference:'stripe:invoice:'+invoice.id,amount_cents:invoice.amount_paid,period_start:b.timestamp(period.start),period_end:b.timestamp(period.end),payment_intents:ids,risk:evidence.some(p=>p.risk)}}
async function riskPayload(o,type,live){let pi=b.id(o.payment_intent);if(!pi&&o.charge){const c=await stripeObject('charges',b.id(o.charge),live);pi=b.id(c.payment_intent)}if(!pi)return null;
const rows=await b.dbRead('parteatout_billing_payments?payment_intents=cs.'+enc('{'+pi+'}')+'&livemode=eq.'+live+'&select=reference&limit=1');
if(rows.length)return {action:'risk',payment_intent:pi};
const p=await stripeObject('payment_intents',pi,live);if(b.metadata(p.metadata))return {action:'risk',payment_intent:pi};
const payments=await b.stripe('invoice_payments?payment%5Btype%5D=payment_intent&payment%5Bpayment_intent%5D='+enc(pi)+'&limit=100');if(payments.has_more)throw Error('Too many payments');
for(const payment of payments.data){const inv=await stripeObject('invoices',b.id(payment.invoice),live);const subId=subscriptionID(inv);if(subId&&await subscriptionMap(await stripeObject('subscriptions',subId,live)))return {action:'risk',payment_intent:pi}}
return null}
async function payloadFor(event,type,live){
const id=sourceId(event);
if(checkoutTypes.includes(type)){
const s=await stripeObject('checkout/sessions',id,live),m=b.metadata(s.metadata);if(!m)return null;const plan=b.PLAN[m.plan];if(s.mode!==plan.mode||s.currency!=='usd'||s.amount_total!==plan.amount)throw Error('Checkout price mismatch');
const common={...m,session_id:s.id,subscription_id:b.id(s.subscription)||null,customer_id:b.id(s.customer)||null};
if(s.status==='expired'||type==='checkout.session.async_payment_failed'&&s.payment_status!=='paid')return {action:'session',...common,state:s.status==='expired'?'expired':'failed'};
if(s.payment_status!=='paid')return {action:'session',...common,state:'pending'};
if(plan.mode==='subscription'){
const sub=await stripeObject('subscriptions',common.subscription_id,live);const invoiceId=b.id(s.invoice)||b.id(sub.latest_invoice);if(!invoiceId)throw Error('Subscription invoice missing');return {...await invoicePayload(await stripeObject('invoices',invoiceId,live),live),session_id:s.id};
}
const evidence=await paymentEvidence(b.id(s.payment_intent),live);if(evidence.amount!==plan.amount)throw Error('Payment amount mismatch');return {action:'paid',...common,reference:'stripe:session:'+s.id,amount_cents:s.amount_total,period_start:b.timestamp(evidence.created),period_end:b.timestamp(evidence.created+7*86400),payment_intents:[evidence.id],risk:evidence.risk};
}
if(invoiceTypes.includes(type))return invoicePayload(await stripeObject('invoices',id,live),live);
if(subscriptionTypes.includes(type)){const sub=await stripeObject('subscriptions',id,live),m=await subscriptionMap(sub);return m?{action:'subscription',...m,subscription_id:sub.id,customer_id:b.id(sub.customer),subscription_state:sub.status}:null}
if(riskTypes.includes(type)){const resource=type==='charge.refunded'?'charges':type==='charge.dispute.created'?'disputes':'radar/early_fraud_warnings';return riskPayload(await stripeObject(resource,id,live),type,live)}
return null;
}
module.exports=async(req,res)=>{res.setHeader('Cache-Control','no-store');if(req.method!=='POST')return res.status(405).end();
try{const secrets=[process.env.STRIPE_WEBHOOK_SECRET,process.env.STRIPE_THIN_WEBHOOK_SECRET,process.env.STRIPE_SNAPSHOT_WEBHOOK_SECRET];if(!secrets.some(Boolean))throw new b.HttpError(503,'Webhook signing secret missing');const raw=await b.rawBody(req);if(!b.verify(raw,req.headers['stripe-signature'],secrets))return res.status(400).end();const event=JSON.parse(raw.toString('utf8'));const type=String(event.type||'').replace(/^v1\./,'');
if(!types.has(type))return res.json({received:true});
const live=b.mode();if(event.livemode!==undefined&&event.livemode!==live)throw new b.HttpError(400,'Webhook mode mismatch');if(event.account&&live&&event.account!=='acct_1CUeLLAHVk4mmSUG')throw new b.HttpError(400,'Webhook account mismatch');if(typeof event.id!=='string'||!event.id)throw new b.HttpError(400,'Event ID missing');
const seen=await b.dbRead('parteatout_billing_events?event_id=eq.'+enc(event.id)+'&select=event_id&limit=1');if(seen.length)return res.json({received:true,duplicate:true});
const payload=await payloadFor(event,type,live);if(!payload)return res.json({received:true,ignored:true});
const result=await b.rpc('parteatout_billing_event',{p_event:event.id,p_type:type,p_live:live,p_payload:payload});return res.json({received:true,result});
}catch(e){return res.status(e instanceof b.HttpError&&[400,413].includes(e.status)?e.status:503).json({error:'Webhook processing failed; retry required'})}};
module.exports.config={api:{bodyParser:false}};
module.exports.payloadFor=payloadFor;
