const CACHE='parteatout-shell-v3';
const STATIC=['/offline.html','/manifest.webmanifest','/icon.svg','/assets/pwa-icon-180.png','/assets/pwa-icon-192.png','/assets/pwa-icon-512.png','/pwa.js','/workspaceartifactsparteatout-logo.png','/assets/parteatout-menu-card.webp'];
const PAGES=['/','/index.html','/accounts.html','/pickup.html','/menu.html','/offline.html'];
self.addEventListener('install',e=>e.waitUntil(caches.open(CACHE).then(c=>c.addAll(STATIC)).then(()=>self.skipWaiting())));
self.addEventListener('activate',e=>e.waitUntil(caches.keys().then(keys=>Promise.all(keys.filter(k=>k.startsWith('parteatout-shell-')&&k!==CACHE).map(k=>caches.delete(k)))).then(()=>self.clients.claim())));
self.addEventListener('fetch',e=>{
 const u=new URL(e.request.url);
 if(e.request.method!=='GET'||u.origin!==self.location.origin)return;
 if(e.request.mode==='navigate'&&PAGES.includes(u.pathname)){
   e.respondWith(fetch(e.request).catch(async()=>{const c=await caches.open(CACHE);return await c.match('/offline.html')||Response.error()}));
 }else if(STATIC.includes(u.pathname)){
   e.respondWith(fetch(e.request).catch(async()=>{const c=await caches.open(CACHE);return await c.match(u.pathname)||Response.error()}));
 }
});
