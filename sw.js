/* Corduroy offline support. The app page loads from the network when it can and
   falls back to the saved copy in a dead zone. Libraries, fonts and photos are
   served from the saved copy and refreshed in the background. Account and crew
   data always go to the network. */
var V='corduroy-v2';
var SHELL=['./','index.html','manifest.webmanifest','icons/icon-192.png','icons/icon-512.png','photos/breckenridge.jpg','photos/vail.jpg','photos/zermatt.jpg'];
self.addEventListener('install',function(e){e.waitUntil(caches.open(V).then(function(c){return c.addAll(SHELL)}).then(function(){return self.skipWaiting()}))});
self.addEventListener('activate',function(e){e.waitUntil(caches.keys().then(function(ks){return Promise.all(ks.filter(function(k){return k!==V}).map(function(k){return caches.delete(k)}))}).then(function(){return self.clients.claim()}))});
self.addEventListener('fetch',function(e){
  var r=e.request;if(r.method!=='GET')return;
  var u=new URL(r.url);
  if(/supabase\.co$/.test(u.hostname))return;
  if(r.mode==='navigate'||(u.origin===location.origin&&/\/(index\.html)?$/.test(u.pathname))){
    e.respondWith(fetch(r).then(function(res){var cp=res.clone();caches.open(V).then(function(c){c.put('index.html',cp)});return res}).catch(function(){return caches.match('index.html')}));
    return;
  }
  var lib=/cdn\.jsdelivr\.net|cdnjs\.cloudflare\.com|fonts\.(googleapis|gstatic)\.com/.test(u.hostname);
  if(u.origin===location.origin||lib){
    e.respondWith(caches.open(V).then(function(c){return c.match(r).then(function(hit){
      var net=fetch(r).then(function(res){if(res&&(res.ok||res.type==='opaque'))c.put(r,res.clone());return res}).catch(function(){return hit});
      return hit||net;
    })}));
  }
});
