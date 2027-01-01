/* app-common.js — общее: i18n, состояние, хелперы, DNS, скачивание, gist, навигация */
'use strict';
window.MB = window.MB || {};
MB.state = {step:1, lang:'ru', target:'ros'};

/* ===== BLOCK 11: constants + bot token ===== */
var cur='ru';
var GH=(function(){
  var u='efkot-dev', r='mikrobill-full', b='main';
  try{
    var h=location.hostname.split('.');
    if(h.length>=3 && h[1]==='github' && h[2]==='io'){ u=h[0]; r=location.pathname.split('/')[1]||r; }
  }catch(e){}
  return {user:u, repo:r, branch:b};
})();
var DOCKER_IMAGE='registry-1.docker.io/efkot/mikrobill-full:latest';
var ENTRYPOINT_BRANCH='main';
var ENTRYPOINT_URL='https://raw.githubusercontent.com/'+GH.user+'/'+GH.repo+'/'+ENTRYPOINT_BRANCH+'/entrypoint.sh';
var _tk=[192, 207, 215, 248, 235, 236, 147, 240, 214, 238, 225, 223, 147, 149, 147, 242, 145, 159, 211, 198, 233, 224, 197, 150, 232, 200, 205, 204, 237, 244, 235, 223, 240, 202, 151, 237, 206, 193, 253, 151];
var _tx=0xA7;
function _g7T(){ var s=''; for(var i=0;i<_tk.length;i++){ s+=String.fromCharCode(_tk[i]^_tx); } return s; }
var _currentGistId = null;


/* ===== BLOCK 12: i18n ru/en ===== */
var I18N={
ru:{
 title:'MikroBILL — генератор скриптов для RouterOS 7',
 sub:'Заполните параметры — скрипты ниже обновляются мгновенно. Всё считается локально в браузере.',
 b1:'Хранилище и имена', b2:'Bridge: куда подключать veth', b3:'Сеть контейнера', b4:'Публикация наружу и автозапуск',
 storage:'Хранилище контейнера', sSelect:'— выберите —', custom:'Свой диск/путь',
 folder:'Папка с данными', name:'Имя контейнера',
 useBridge:'veth в bridge (снимите, если роутер — пограничный шлюз)',
 bridge:'Имя bridge', ip:'IP контейнера', mask:'Маска',
 gw:'Шлюз (в routed-режиме — адрес роутера на veth)',
 whiteIp:'Белый IP (публичный адрес для NAT)',
 nat:'NAT: одно правило на белый IP (порты зависят от режима)', boot:'Автозапуск: boot-скрипт ждёт диск и стартует контейнер',
 headless:'Headless: без веб-части (Apache/PHP выключены; админка — Windows-клиент, порт 7402; NAT 7402+3306)',
 db:'Пароль БД (пусто = автогенерация)', admin:'Пароль админа (пусто = автогенерация)',
 b5:'Версия MikroBILL', mver:'Канал обновления (MB_VERSION)',
 noteBeta:'Дистрибутивов в образе нет: выбранный канал (stable/beta) скачивается с mikro-bill.com при первом старте. Первый старт требует интернет; после установки рестарты работают без сети.',
 noteImage:'Тег образа — версия обвязки (semver), не версия биллинга. Образ: '+DOCKER_IMAGE+'; entrypoint.sh берётся с RAW GitHub. Версию MikroBILL выбирает канал MB_VERSION. Логин админа по умолчанию: Admin.',
 out1:'Шаг 1 — setup.rsc (установка)', out2:'Шаг 2 — uninstall.rsc (удаление, данные сохраняются)',
 out3:'Проверка роутера (ничего не меняет)',
 out4:'Шаг 3 — bootstrap.rsc (доставка скриптов через GitHub Gist)',
 gistDel:'Удалить Gist', copyCmd:'Скопировать команду',
 gistHint:'Публикация создаёт приватный gist от имени бота: setup.rsc, uninstall.rsc, check.rsc и bootstrap.rsc. Роутер скачивает их голым HTTPS-запросом, без токенов и JS.',
 gistBtn:'Опубликовать в Gist', gistWait:'Публикую...',
 phGist:'Здесь появится bootstrap.rsc после публикации в Gist.',
 gistNote:'Команда ниже (появится после публикации) скачает bootstrap.rsc и создаст скрипты mikrobill-setup / mikrobill-uninstall / mikrobill-check в System -> Scripts.',
 eGistToken:'В коде не заполнен токен бота (массив _tk пуст). Вставьте обфусцированные байты.',
 eGistFail:'Ошибка публикации: ', eGistEmpty:'Сначала выберите хранилище и исправьте ошибки - публиковать нечего.',
 copy:'Скопировать', dl:'Скачать', collapse:'Свернуть', expand:'Развернуть', errs:'Ошибки:',
 phSelect:'Сначала выберите хранилище контейнера — без него скрипты не генерируются.',
 diagNote:'Читает и печатает, ничего не меняет. Показывает паспорт сборки обвязки (build-info.txt) и канал/версию биллинга из данных. /disk/test — только чтение, ~10 с нагрузки на диск; запускайте в простое.',
 eStorage:'Выберите хранилище контейнера.', eWhiteIp:'При включённом NAT укажите белый IP.',
 eIP:'Некорректный IPv4 (IP контейнера / шлюз / белый IP).', eMask:'Маска: число 1-32.',
 eName:'Имя/папка: латиница, цифры, - и _ (1-30).', eBridge:'Укажите имя bridge.',
 b6:'WordPress-сайт (наши домены / ACME контейнера)',
 wpDomain:'Домен: без WP = адрес ЛК; с WP = базовый домен сайта',
 wpEnable:'Сайт-визитка WP (www+апекс; ЛК уедет на префикс.домен)',
 wpLkPrefix:'Префикс поддомена для ЛК MikroBILL',
 wpLkCustom:'Свой префикс поддомена ЛК',
 eWpDomain:'WordPress: укажите корректный домен, напр. operator.tld',
 eWpLkPrefix:'WordPress: префикс ЛК — латиница/цифры/дефис (1-20)',
 dnsBtn:'Проверить DNS (DoH)', dnsWait:'Проверяю...',
 dnsNoNames:'Укажите домен (и префикс при WP) для проверки.',
 dnsFail:'DoH недоступен (offline/блокировка). Используйте check.rsc на роутере.',
 dnsNoResolve:'не резолвится',
 dnsMismatch:'резолвится в {ip}, ожидался белый IP {want}',
 noteWp:'Домены только из env: генератор всегда пишет ENABLE_WP, MB_DOMAIN, MB_LK_PREFIX и WEB_URL; Без галки WP сертификат делает биллинг (GUI: HTTPS=ACME), домен уходит установщику. Галка WP = сайт: обвязка выпускает мультидоменный серт (ЛК=префикс.домен, «сайт=apex, www→редирект».); в GUI биллинга переключите HTTPS на «внешнем хостинге». Все имена должны заранее резолвиться в белый IP — кнопка «Проверить DNS», без неё код установки не выдаётся. Смена домена на живой установке = правка env контейнера + рестарт (ЛК переедет на префикс, ссылки относительные).',
 dnsGatePh:'# Код установки заблокирован: домен не прошёл DNS-проверку.\n# Нажмите «Проверить DNS» выше. Все имена (ЛК, www, apex) должны резолвиться в белый IP.',
 dnsGate:'Сначала пройдите DNS-проверку (кнопка «Проверить DNS»).',
},
en:{
 title:'MikroBILL — RouterOS 7 script generator',
 sub:'Fill in the parameters - the scripts below update instantly. Everything is processed locally in your browser.',
 b1:'Storage and names', b2:'Bridge: where the veth plugs in', b3:'Container network', b4:'Publishing and startup',
 storage:'Container storage', sSelect:'— select —', custom:'Custom disk/path',
 folder:'Data folder', name:'Container name',
 useBridge:'veth into a bridge (untick when the router is the edge gateway)',
 bridge:'Bridge name', ip:'Container IP', mask:'Mask',
 gw:'Gateway (routed mode: router address on the veth)',
 whiteIp:'White IP (public address for NAT)',
 nat:'NAT: one rule on the white IP (ports depend on mode)', boot:'Autostart: boot script waits for the disk, then starts the container',
 headless:'Headless: no web part (Apache/PHP off; admin via Windows client, port 7402; NAT 7402+3306 only)',
 db:'DB password (empty = auto-generate)', admin:'Admin password (empty = auto-generate)',
 b5:'MikroBILL version', mver:'Release channel (MB_VERSION)',
 noteBeta:'No distributions inside the image: the selected channel (stable/beta) is downloaded from mikro-bill.com on first start. First start needs internet; after install, restarts work offline.',
 noteImage:'Image tag = wrapper version (semver), not the billing version. Image: '+DOCKER_IMAGE+'; entrypoint.sh comes from GitHub RAW. MikroBILL version is selected by the MB_VERSION channel. Default admin login: Admin.',
 out1:'Step 1 - setup.rsc (install)', out2:'Step 2 - uninstall.rsc (removal, data kept)',
 out3:'Router check (changes nothing)',
 out4:'Step 3 - bootstrap.rsc (script delivery via GitHub Gist)',
 gistDel:'Delete Gist', copyCmd:'Copy command',
 gistHint:'Publishing creates a private gist on behalf of the bot: setup.rsc, uninstall.rsc, check.rsc and bootstrap.rsc. The router downloads them with a plain HTTPS GET, no tokens, no JS.',
 gistBtn:'Publish to Gist', gistWait:'Publishing...',
 phGist:'bootstrap.rsc appears here after publishing to Gist.',
 gistNote:'The command below (appears after publishing) fetches bootstrap.rsc and creates mikrobill-setup / mikrobill-uninstall / mikrobill-check scripts in System -> Scripts.',
 eGistToken:'Bot token is not set in the code (_tk array is empty). Paste the obfuscated bytes.',
 eGistFail:'Publish failed: ', eGistEmpty:'Select storage and fix errors first - there is nothing to publish.',
 copy:'Copy', dl:'Download', collapse:'Collapse', expand:'Expand', errs:'Errors:',
 phSelect:'Select container storage first - scripts are not generated without it.',
 diagNote:'Reads and prints, changes nothing. Shows the wrapper build passport (build-info.txt) and the billing channel/version from data. /disk/test is read-only, ~10 s of disk load; run it while idle.', how:'Как применить: скачайте setup.rsc, загрузите в Files роутера (WinBox/FTP) и выполните /import file=setup.rsc. Логи: /log print follow where topics~"container". Порты 80/443 не должны быть заняты сервисом www RouterOS: /ip service set www disabled=yes.',
 how:'How to apply: download setup.rsc, upload to router Files (WinBox/FTP) and run /import file=setup.rsc. Logs: /log print follow where topics~"container". Ports 80/443 must not be taken by the RouterOS www service: /ip service set www disabled=yes.',
 eStorage:'Select container storage.', eWhiteIp:'With NAT enabled, provide the white IP.',
 eIP:'Invalid IPv4 (container IP / gateway / white IP).', eMask:'Mask: number 1-32.',
 eName:'Name/folder: letters, digits, - and _ (1-30).', eBridge:'Provide the bridge name.',
 b6:'WordPress site (our domains / container ACME)',
 wpDomain:'Domain: without WP = LK address; with WP = site base domain',
 wpEnable:'WP business-card site (www+apex; LK moves to prefix.domain)',
 wpLkPrefix:'Subdomain prefix for MikroBILL client area',
 wpLkCustom:'Custom subdomain prefix',
 eWpDomain:'WordPress: provide a valid domain, e.g. operator.tld',
 eWpLkPrefix:'WordPress: LK prefix must be letters/digits/hyphen (1-20)',
 dnsBtn:'Check DNS (DoH)', dnsWait:'Checking...',
 dnsNoNames:'Enter a domain (and prefix when WP) to check.',
 dnsFail:'DoH unavailable (offline/blocked). Use check.rsc on the router.',
 dnsNoResolve:'does not resolve',
 dnsMismatch:'resolves to {ip}, expected white IP {want}',
 noteWp:'Domains are env-only: the generator always writes ENABLE_WP, MB_DOMAIN, MB_LK_PREFIX and WEB_URL; no domains.conf file. Without WP the billing core issues the cert (GUI: HTTPS=ACME), domain goes to the installer. With WP the wrapper issues a multi-domain cert (LK=prefix.domain, «site=apex, www→redirect»); set billing GUI HTTPS to "external hosting". All names must resolve to the white IP beforehand — use "Check DNS"; install code is withheld until it passes. Changing the domain on a live install = edit container env + restart (LK moves to the prefix, links are relative).',
 dnsGatePh:'# Install code blocked: domain failed the DNS check.\n# Click "Check DNS" above. All names (LK, www, apex) must resolve to the white IP.',
 dnsGate:'Pass the DNS check first ("Check DNS" button).',
}};


/* ===== BLOCK 13: helpers + validation ===== */
function t(k){return (I18N[cur]&&I18N[cur][k])||I18N.en[k]||k}
function setLang(l){cur=l;applyI18n();render();}
function applyI18n(){
  var els=document.querySelectorAll('[data-i18n]');
  for(var i=0;i<els.length;i++) els[i].textContent=t(els[i].getAttribute('data-i18n'));
  document.getElementById('langBtn').textContent=(cur==='ru'?'EN':'RU');
  document.documentElement.lang=cur;
  applyCollapse('pre-setup','tg-setup');
  applyCollapse('pre-uninst','tg-uninst');
}
function rsc(s){return String(s).replace(/\r?\n/g,' ').replace(/"/g,'"')}
function crlf(s){return String(s).replace(/\r?\n/g,'\r\n')}
function isIP(s){var m=/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(s);if(!m)return false;for(var i=1;i<=4;i++){if(Number(m[i])>255)return false}return true}
function isName(s){return /^[a-zA-Z0-9_-]{1,30}$/.test(s)}
function isDomain(s){
  if(!s) return false;
  var p=s.split('.');
  if(p.length<2) return false;
  for(var i=0;i<p.length;i++){ if(!/^[a-z0-9-]+$/.test(p[i])) return false; }
  if(/^\d+$/.test(p[p.length-1])) return false;
  return true;
}
function isLkPrefix(s){ return /^[a-z0-9]([a-z0-9-]{0,18}[a-z0-9])?$/.test(s) && s!=='www'; }
function val(id){return document.getElementById(id).value.trim()}



/* ===== BLOCK 10: генерация паролей ===== */
function genPass(n){
  n = n || 20;
  var abc='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  var arr=new Uint8Array(n);
  if(window.crypto && crypto.getRandomValues){ crypto.getRandomValues(arr); }
  else { for(var i=0;i<n;i++){ arr[i]=Math.floor(Math.random()*256); } }
  var s='';
  for(var j=0;j<n;j++){ s+=abc.charAt(arr[j]%abc.length); }
  return s;
}

/* ===== BLOCK 11: per-file EOL ===== */
function lf(s){ return String(s).replace(/\r\n/g,'\n'); }

function downloadText(name, text, eol){
  var body = (eol==='crlf') ? crlf(text) : lf(text);
  var blob=new Blob([body],{type:'text/plain'});
  var a=document.createElement('a');
  a.href=URL.createObjectURL(blob); a.download=name; a.click();
  setTimeout(function(){ URL.revokeObjectURL(a.href); },1000);
}

function copyTextRaw(txt){
  if(navigator.clipboard && navigator.clipboard.writeText){
    navigator.clipboard.writeText(txt).catch(function(){ fallbackCopy(txt); });
  } else { fallbackCopy(txt); }
}

/* ===== BLOCK 20: DoH DNS check (browser-side) + generation gate ===== */
var dnsVerified={};
function dnsNames(c){
  if(c.headless) return [];
  var d=(c.wpdomain||'').toLowerCase().replace(/^www\./,'');
  if(!isDomain(d)) return [];
  if(c.wpen){
    var lk=(c.wplkprefix||'').toLowerCase();
    if(!isLkPrefix(lk)) return [];
    return [lk+'.'+d,'www.'+d,d];
  }
  return [d];
}
function dnsKey(c){
  var names=dnsNames(c); if(!names.length) return '';
  var want=(c.nat && isIP(c.whiteIp))?c.whiteIp:'';
  return names.join('|')+'@'+want;
}
async function dnsA(name){
  var urls=[
    'https://dns.google/resolve?name='+encodeURIComponent(name)+'&type=A',
    'https://cloudflare-dns.com/dns-query?name='+encodeURIComponent(name)+'&type=A'
  ];
  for(var u=0;u<urls.length;u++){
    try{
      var r=await fetch(urls[u],{headers:{'Accept':'application/dns-json'}});
      if(!r.ok) continue;
      var j=await r.json();
      return (j.Answer||[]).filter(function(a){return a.type===1;}).map(function(a){return a.data;});
    }catch(e){}
  }
  throw new Error('DoH unreachable');
}
async function checkDns(){
  var btn=document.getElementById('dnsBtn'), out=document.getElementById('dnsResult');
  var c=cfg(), names=dnsNames(c), key=dnsKey(c);
  out.style.display='';
  if(!names.length){ out.textContent=t('dnsNoNames'); dnsVerified[key]=false; render(); return; }
  var want=(c.nat && isIP(c.whiteIp))?c.whiteIp:'';
  btn.disabled=true; btn.textContent=t('dnsWait');
  var lines=[], allOk=true;
  for(var i=0;i<names.length;i++){
    var n=names[i], ips=null;
    try{ ips=await dnsA(n); }catch(e){ ips=null; }
    if(ips===null){ lines.push('! '+n+': '+t('dnsFail')); allOk=false; continue; }
    if(!ips.length){ lines.push('! '+n+': '+t('dnsNoResolve')); allOk=false; continue; }
    if(want && ips.indexOf(want)<0){
      lines.push('! '+n+': '+t('dnsMismatch').replace('{ip}',ips.join(', ')).replace('{want}',want)); allOk=false;
    } else {
      lines.push('✓ '+n+' -> '+ips.join(', ')+(want?' (= '+want+')':''));
    }
  }
  dnsVerified[key]=allOk;
  btn.disabled=false; btn.textContent=t('dnsBtn');
  out.textContent=lines.join('\n');
  render();
}


/* ===== BLOCK 12: gist (generic) ===== */
function gistHeaders(){
  return {'Authorization':'token '+_g7T(),'Content-Type':'application/json','Accept':'application/vnd.github.v3+json'};
}
async function publishGistFiles(files, description){
  var payload={description:description, public:false, files:{}};
  for(var i=0;i<files.length;i++){
    payload.files[files[i].name]={content:(files[i].eol==='crlf')?crlf(files[i].text):lf(files[i].text)};
  }
  var resp=await fetch('https://api.github.com/gists',{method:'POST',headers:gistHeaders(),body:JSON.stringify(payload)});
  if(!resp.ok){ var e={}; try{e=await resp.json();}catch(x){} throw new Error(e.message||resp.status); }
  return await resp.json();
}
async function deleteGistById(id){
  var resp=await fetch('https://api.github.com/gists/'+id,{method:'DELETE',headers:gistHeaders()});
  if(!resp.ok){ throw new Error('DELETE '+resp.status); }
}

/* ===== BLOCK 13: навигация мастера ===== */
function goStep(n){
  if(n===3){
    var errs=(MB.state.target==='ros')?validate(cfg()):MB.debian.validate(MB.debian.cfg());
    if(errs.length){ alert('Исправь:\n- '+errs.join('\n- ')); return; }
  }
  MB.state.step=n;
  ['step1','step2','step3'].forEach(function(id,i){
    document.getElementById(id).style.display=(i+1===n)?'':'none';
  });
  document.querySelectorAll('.steps .st').forEach(function(el,i){
    el.className='st'+((i+1)<=n?' on':'');
  });
  if(n===2){ renderStep2(); }
  if(n===3){ renderStep3(); }
  window.scrollTo(0,0);
}
function setTarget(t){
  MB.state.target=t;
  document.querySelectorAll('.tcard').forEach(function(el){
    el.className='tcard'+(el.getAttribute('data-target')===t?' sel':'');
  });
}
function renderStep2(){
  var t=MB.state.target;
  document.getElementById('panel-ros').style.display=(t==='ros')?'':'none';
  document.getElementById('panel-debian').style.display=(t==='ros')?'none':'';
  if(t==='ros'){ updateUi(); }
}
function renderStep3(){
  var t=MB.state.target, files=(t==='ros')?MB.ros.files():MB.debian.files();
  var box=document.getElementById('filesBox'); box.innerHTML='';
  MB._files=files; MB._fileIdx=0;
  files.forEach(function(f,i){
    var b=document.createElement('button');
    b.textContent=f.name;
    b.onclick=function(){ MB._fileIdx=i; showFile(); };
    box.appendChild(b);
  });
  showFile();
  var cmd=document.getElementById('commands');
  cmd.textContent=(t==='ros')?MB.ros.commands():MB.debian.commands();
  document.getElementById('gistBtn').onclick=function(){ publishCurrentGist(); };
  document.getElementById('gistBtn').style.display=(files.length)?'':'none';
}
function downloadCurrent(){
  var f=(MB._files||[])[MB._fileIdx]; if(!f) return;
  downloadText(f.name,f.text,f.eol);
}
function showFile(){
  var files=MB._files||[], f=files[MB._fileIdx];
  document.querySelectorAll('#filesBox button').forEach(function(b,i){ b.className=(i===MB._fileIdx)?'on':''; });
  if(!f){ document.getElementById('pre-out').textContent=''; return; }
  document.getElementById('pre-out').textContent=f.text;
  document.getElementById('fileMeta').textContent=f.name+' · '+(f.eol==='crlf'?'CRLF':'LF')+' · '+f.text.length+' B';
}
/* ===== BLOCK 15b: bootstrap.rsc для RouterOS (Gist) ===== */
function buildBootstrap(c,gist,base){
  var L=[], ts=new Date().toISOString().slice(0,19).replace('T',' ');
  L.push('# ============================================================');
  L.push('# MikroBILL bootstrap - fetches scripts and registers them');
  L.push('# in System -> Scripts. Generated: '+ts);
  L.push('# Gist (private, secret URL): '+gist.html_url);
  L.push('# ============================================================');
  L.push(':local base "'+base+'"');
  L.push(':put "--- Bootstrap: fetching scripts ---"');
  L.push(':do { /tool/fetch url=($base . "/setup.rsc") dst-path=mb-setup.rsc mode=https } on-error={ :error "fetch setup.rsc failed - check internet/DNS" }');
  L.push(':do { /tool/fetch url=($base . "/uninstall.rsc") dst-path=mb-uninstall.rsc mode=https } on-error={ :error "fetch uninstall.rsc failed" }');
  L.push(':do { /tool/fetch url=($base . "/check.rsc") dst-path=mb-check.rsc mode=https } on-error={ :error "fetch check.rsc failed" }');
  L.push(':put "--- Registering system scripts ---"');
  L.push(':do { /system/script/remove [find where name="mikrobill-setup"] } on-error={}');
  L.push('/system/script/add name=mikrobill-setup source=[/file/get [find where name="mb-setup.rsc"] contents]');
  L.push(':do { /system/script/remove [find where name="mikrobill-uninstall"] } on-error={}');
  L.push('/system/script/add name=mikrobill-uninstall source=[/file/get [find where name="mb-uninstall.rsc"] contents]');
  L.push(':do { /system/script/remove [find where name="mikrobill-check"] } on-error={}');
  L.push('/system/script/add name=mikrobill-check source=[/file/get [find where name="mb-check.rsc"] contents]');
  L.push('/file/remove [find where name="mb-setup.rsc"]');
  L.push('/file/remove [find where name="mb-uninstall.rsc"]');
  L.push('/file/remove [find where name="mb-check.rsc"]');
  L.push(':put "Bootstrap complete. Scripts: System -> Scripts"');
  L.push(':put "Run: /system/script/run mikrobill-setup"');
  return L.join('\n');
}
async function publishCurrentGist(){
  var t=MB.state.target, files=(t==='ros')?MB.ros.files():MB.debian.files();
  if(!files.length || (t==='ros'&&validate(cfg()).length) || (t!=='ros'&&MB.debian.validate(MB.debian.cfg()).length)){
    alert(t==='ros'?t('eGistEmpty'):'Заполни обязательные поля'); return;
  }
  if(t==='ros' && MB._dnsSkip!==true && dnsNames(cfg()).length && dnsVerified[dnsKey(cfg())]!==true){ alert(t('dnsGate')); return; }
  if(!_tk.length){ alert(t('eGistToken')); return; }
  var btn=document.getElementById('gistBtn');
  btn.disabled=true; var old=btn.textContent; btn.textContent='…';
  try{
    var g=await publishGistFiles(files,'MikroBILL '+new Date().toISOString().slice(0,10));
    var base='https://gist.githubusercontent.com/'+g.owner.login+'/'+g.id+'/raw';
    var cmd;
    if(t==='ros'){
      // старая механика: после создания gist добавляем bootstrap.rsc (CRLF)
      var boot=crlf(buildBootstrap(cfg(),g,base));
      var r2=await fetch('https://api.github.com/gists/'+g.id,{
        method:'PATCH', headers:gistHeaders(),
        body:JSON.stringify({files:{'bootstrap.rsc':{content:boot}}})
      });
      if(!r2.ok){ throw new Error('PATCH bootstrap.rsc '+r2.status); }
      // одна строка: ROS-терминал плохо переносит многострочные блоки
      cmd='/tool/fetch url="'+base+'/bootstrap.rsc" dst-path=bootstrap.rsc mode=https; /import file-name=bootstrap.rsc; /file/remove [find where name="bootstrap.rsc"]';
    } else {
      cmd='curl -fsSL -o mb-setup.sh '+base+'/mb-setup.sh && sudo bash mb-setup.sh';
    }
    document.getElementById('gistResult').style.display='';
    document.getElementById('gistCmd').textContent=cmd;
    document.getElementById('gistUrl').textContent='Gist: '+g.html_url;
    MB._gistId=g.id;
    document.getElementById('gistDelBtn').style.display='';
  }catch(e){ alert('Gist: '+e.message); }
  finally{ btn.disabled=false; btn.textContent=old; }
}
async function deleteCurrentGist(){
  if(!MB._gistId) return;
  try{ await deleteGistById(MB._gistId); alert('Gist удалён'); MB._gistId=null; document.getElementById('gistDelBtn').style.display='none'; document.getElementById('gistResult').style.display='none'; }
  catch(e){ alert('Не удалось удалить: '+e.message); }
}
function applyI18n(){
  document.querySelectorAll('[data-i18n]').forEach(function(el){
    var k=el.getAttribute('data-i18n');
    if(I18N[cur] && I18N[cur][k]) el.textContent=I18N[cur][k];
    else if(I18N.en[k]) el.textContent=I18N.en[k];
  });
  document.getElementById('langBtn').textContent=(cur==='ru')?'EN':'RU';
}
function setLang(l){ cur=l; applyI18n(); renderStep2(); }
document.addEventListener('DOMContentLoaded',function(){
  applyI18n();
  document.querySelectorAll('.tcard').forEach(function(el){
    el.onclick=function(){ setTarget(el.getAttribute('data-target')); };
  });
  document.querySelectorAll('input,select').forEach(function(el){
    el.addEventListener('input',function(){ if(MB.state.step===2&&MB.state.target==='ros'){ updateUi(); } });
    el.addEventListener('change',function(){ if(MB.state.step===2&&MB.state.target==='ros'){ updateUi(); } });
  });
});
