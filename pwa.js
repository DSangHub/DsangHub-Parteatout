(()=>{
 if('serviceWorker'in navigator)navigator.serviceWorker.register('/sw.js').catch(console.error);
 let prompt;const standalone=()=>window.matchMedia('(display-mode: standalone)').matches||navigator.standalone===true;
 const ios=/iPhone|iPad|iPod/.test(navigator.userAgent)||(navigator.platform==='MacIntel'&&navigator.maxTouchPoints>1);
 const b=document.createElement('button');b.type='button';b.hidden=!ios||standalone();b.style.cssText='position:fixed;bottom:16px;right:16px;z-index:100;background:#c2410c;color:white;padding:12px 18px;border:0;border-radius:14px;font:600 16px system-ui;box-shadow:0 2px 8px #0003';
 const banner=document.createElement('div');banner.setAttribute('role','status');banner.style.cssText='position:sticky;top:0;z-index:110;background:#7c2d12;color:white;padding:12px;text-align:center;font:600 14px system-ui';
 const es=()=>document.documentElement.lang==='es';
 function label(){b.textContent=es()?'Instalar Parteatout':'Install Parteatout';banner.textContent=es()?'Sin conexión. Conéctate para iniciar sesión, consultar menús y realizar pedidos o pagos.':'Offline. Reconnect to sign in, view current menus, place orders or make payments.'}
 function network(){banner.hidden=navigator.onLine!==false}
 label();network();document.body.prepend(banner);document.body.append(b);
 new MutationObserver(label).observe(document.documentElement,{attributes:true,attributeFilter:['lang']});
 window.addEventListener('online',network);window.addEventListener('offline',network);
 window.addEventListener('beforeinstallprompt',e=>{e.preventDefault();if(!standalone()){prompt=e;b.hidden=false}});
 b.onclick=async()=>{if(standalone())return;if(!prompt){if(ios)window.alert(es()?'En Safari, toca Compartir y Añadir a pantalla de inicio.':'In Safari, tap Share, then Add to Home Screen.');return}try{await prompt.prompt();await prompt.userChoice}finally{prompt=null;b.hidden=!ios||standalone()}};
 window.addEventListener('appinstalled',()=>{b.hidden=true;prompt=null});
})();
