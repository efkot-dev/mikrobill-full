/* app-ros.js — RouterOS: форма, валидация, генераторы setup/uninstall/check */
'use strict';
window.MB = window.MB || {};
(function(){
/* ===== BLOCK 14: cfg / validate / updateUi ===== */
function cfg(){
  var sel=val('storage');
  var disk=(sel==='__custom')?(val('storageCustom')||''):sel;
  var lkSel=val('wplkprefix');
  var lk=(lkSel==='__custom')?val('wplkcustom'):lkSel;
    return {disk:disk, folder:val('folder'), name:val('cname'),
          headless:document.getElementById('headless').checked,
          useBridge:document.getElementById('usebridge').checked,
          bridge:val('bridge'), ip:val('ip'), mask:val('mask'), gw:val('gw'),
          whiteIp:val('whiteip'),
          db:document.getElementById('dbpass').value,
          admin:document.getElementById('adminpass').value,
          nat:document.getElementById('nat').checked,
          boot:document.getElementById('boot').checked,
          mver:val('mver'),
          wpen:document.getElementById('wpen').checked && !document.getElementById('headless').checked,
          wpdomain:document.getElementById('headless').checked?'':val('wpdomain'),
          wplkprefix:lk};
}
function validate(c){
  var e=[];
  if(!c.disk) e.push(t('eStorage'));
  if(!isName(c.folder)) e.push(t('folder')+': '+c.folder);
  if(!isName(c.name)) e.push(t('name')+': '+c.name);
  if(c.useBridge && !isName(c.bridge)) e.push(t('eBridge'));
  if(!isIP(c.ip)||!isIP(c.gw)) e.push(t('eIP'));
  if(!/^\d{1,2}$/.test(c.mask)||Number(c.mask)<1||Number(c.mask)>32) e.push(t('eMask'));
  if(c.nat && !isIP(c.whiteIp)) e.push(t('eWhiteIp'));
  if(c.wpen){
    if(!isDomain(c.wpdomain.toLowerCase().replace(/^www\./,''))) e.push(t('eWpDomain'));
    if(!isLkPrefix(c.wplkprefix.toLowerCase())) e.push(t('eWpLkPrefix'));
  } else if(c.wpdomain){
    if(!isDomain(c.wpdomain.toLowerCase().replace(/^www\./,''))) e.push(t('eWpDomain'));
  }
  return e;
}
function updateUi(){
  document.getElementById('wpBlock').style.display =
      document.getElementById('headless').checked ? 'none' : '';
  document.getElementById('lbl-custom').style.display =
      (val('storage')==='__custom') ? '' : 'none';
  document.getElementById('bridge').parentElement.style.display =
      document.getElementById('usebridge').checked ? '' : 'none';
  document.getElementById('whiteip').parentElement.style.display =
      document.getElementById('nat').checked ? '' : 'none';
  document.getElementById('wpFields').style.display =
      document.getElementById('wpen').checked ? '' : 'none';
  document.getElementById('lbl-wplkcustom').style.display =
      (val('wplkprefix')==='__custom') ? '' : 'none';
  var d=val('wpdomain').toLowerCase().replace(/^www\./,'');
  var lk=val('wplkprefix'); if(lk==='__custom') lk=val('wplkcustom');
  var hint=document.getElementById('wpHint');
  if(document.getElementById('wpen').checked && d && lk && isDomain(d) && isLkPrefix(lk)){
    hint.style.display='';
    hint.textContent=(cur==='ru'?'ЛК: ':'LK: ')+lk+'.'+d+' | '+(cur==='ru'?'сайт: ':'site: ')+d+(cur==='ru'?' (www → редирект)':' (www → redirect)');
  } else if(d && isDomain(d)){
    hint.style.display='';
    hint.textContent=(cur==='ru'?'ЛК: ':'LK: ')+d+' (ACME '+(cur==='ru'?'биллинга':'billing')+')';
  } else {
    hint.style.display='none';
    hint.textContent='';
  }
}


/* ===== BLOCK 15: buildSetup =====
   Env: MB_VERSION + ENABLE_WP/MB_DOMAIN/MB_LK_PREFIX/WEB_URL + опциональные пароли.
   Домены только из env, сеть/БД-имена -> автодефолты. */
function buildSetup(c){
  var L=[], ts=new Date().toISOString().slice(0,19).replace('T',' ');
  L.push('# ============================================================');
  L.push('# MikroBILL install script for RouterOS 7 (no Cyrillic: UTF-8 safe)');
  L.push('# Generated: '+ts);
  L.push('# Storage: '+c.disk+'/'+c.folder+' | Container: '+c.name+' @ '+c.ip+'/'+c.mask+' gw '+c.gw);
  L.push('# Network: '+(c.useBridge?'veth in bridge '+c.bridge:'routed veth (router is the edge gateway)'));
  if(c.headless) L.push('# Headless: MB_WEB=0 - no Apache/PHP; admin via Windows client on 7402');
  L.push('# Image: '+DOCKER_IMAGE);
  L.push('# Image tag = wrapper version (semver); MikroBILL version = MB_VERSION channel, downloaded at first start');
  L.push('# Version: '+c.mver+' (MB_VERSION)');
  if(c.wpen){
    var wd0=c.wpdomain.toLowerCase().replace(/^www\./,'');
  L.push('# WP env-mode: container owns ACME/https/cron (LK=prefix.domain, site=apex, www redirect).');
  }
  L.push('# ============================================================');
  L.push('');
  L.push(':local problems 0');
  L.push(':local disk "'+c.disk+'"');
  L.push(':local baseDir "'+c.disk+'/'+c.folder+'"');
  L.push(':local containerName "'+c.name+'"');
  L.push(':local globalLayerDir ($disk . "/layers")');
  L.push(':local globalTmpDir ($disk . "/pull")');
  L.push(':local containerIP "'+c.ip+'"');
  L.push(':local containerMask "'+c.mask+'"');
  L.push(':local containerGW "'+c.gw+'"');
  L.push(':local dockerImage "'+DOCKER_IMAGE+'"');
  L.push(':local entrypointUrl "'+ENTRYPOINT_URL+'"');
  L.push(':local mntList "'+c.name+'-data"');
  L.push(':local tag ("mb-" . $containerName)');
  L.push(':local vethName ("veth-" . $containerName)');
  L.push(':local addNat "'+(c.nat?'yes':'no')+'"');
  L.push(':local startBoot "'+(c.boot?'yes':'no')+'"');
  if(c.useBridge) L.push(':local bridgeName "'+c.bridge+'"');
  if(c.nat) L.push(':local whiteIP "'+c.whiteIp+'"');
  L.push('');
  L.push(':log info "--- Preflight ---"');
  L.push(':local yr [:tonum [:pick [/system/clock/get date] 0 4]]');
  L.push(':if ([:typeof $yr] = "nil" or $yr < 2024) do={');
  L.push('  :log warning (" ! Clock says " . [/system/clock/get date] . " - fix it first:")');
  L.push('  :log info "   /system/ntp/client/set enabled=yes servers=216.239.35.0,162.159.200.1"');
  L.push('  :set problems ($problems + 1)');
  L.push('} else={ :log info "ok: clock looks sane" }');
  L.push(':if ([:len [/ip/dns/get servers]] = 0) do={');
  L.push('  :log warning " ! No DNS servers configured. Example:"');
  L.push('  :log info "   /ip/dns/set servers=8.8.8.8,1.1.1.1"');
  L.push('  :set problems ($problems + 1)');
  L.push('} else={ :log info "ok: DNS configured" }');
  L.push(':local hasCont false');
  L.push(':do { :if ([:len [/system/package/find where name~"container"]] > 0) do={ :set hasCont true } } on-error={}');
  L.push(':if (!$hasCont) do={');
  L.push('  :log warning " ! Container package not available. Install the container"');
  L.push('  :log info "   package for your arch from mikrotik.com/download and reboot."');
  L.push('  :set problems ($problems + 1)');
  L.push('} else={ :log info "ok: container package present" }');
  L.push(':if ([:len [/file/find where name=$disk]] = 0) do={');
  L.push('  :log warning (" ! Storage " . $disk . " not found. Check /file/print")');
  L.push('  :set problems ($problems + 1)');
  L.push('} else={ :log info ("ok: storage " . $disk . " present") }');
  L.push(':local freeB 0');
  L.push(':local freeSrc $disk');
  L.push(':do { :set freeB [/disk/get [find where mount-point=$disk] free] } on-error={}');
  L.push(':if ($freeB = 0) do={ :do { :set freeB [/system/resource/get free-hdd-space]; :set freeSrc "internal flash" } on-error={} }');
  var needB=c.wpen?2147483648:1073741824, needGB=c.wpen?'2 GB':'1 GB';
  L.push(':if ($freeB = 0) do={');
  L.push('  :log warning (" ! Cannot read free space of " . $disk . " - need '+needGB+'+ free (check /disk/print)")');
  L.push('  :set problems ($problems + 1)');
  L.push('} else={');
  L.push('  :if ($freeB < '+needB+') do={');
  L.push('    :log warning (" ! Only " . ($freeB / 1048576) . " MB free on " . $freeSrc . " - need '+needGB+'+")');
  L.push('    :set problems ($problems + 1)');
  L.push('  } else={ :log info ("ok: " . ($freeB / 1048576) . " MB free on " . $freeSrc) }');
  L.push('}');
  if(c.useBridge){
    L.push(':if ([:len [/interface/bridge/find where name=$bridgeName]] = 0) do={');
    L.push('  :log warning (" ! Bridge " . $bridgeName . " not found. Check /interface/print")');
    L.push('  :set problems ($problems + 1)');
    L.push('} else={ :log info ("ok: bridge " . $bridgeName . " present") }');
  } else {
    L.push(':log info "ok: routed veth mode selected"');
  }
  L.push('');
  L.push(':if ($problems > 0) do={');
  L.push('  :log warning "Preflight failed - fix the items above and run again."');
  L.push('  :error "preflight failed"');
  L.push('}');
  L.push('');
  L.push('# --- Re-run guard: abort if install artifacts already exist ---');
  L.push(':local audit [:toarray ""]');
  L.push(':local rootDir ($baseDir . "/container")');
  L.push(':if ([:len [/container/find where name=$containerName]] > 0) do={ :set audit ($audit, ("container " . $containerName . " exists")) }');
  L.push(':if ([:len [/interface/veth/find where name=$vethName]] > 0) do={');
  L.push('  :local vaddr ""');
  L.push('  :do { :set vaddr [/interface/veth/get [find where name=$vethName] address] } on-error={}');
  L.push('  :set audit ($audit, ("veth " . $vethName . " exists (" . $vaddr . ")"))');
  L.push('}');
  L.push(':if ([:len [/container/mounts/find where list=$mntList]] > 0) do={ :set audit ($audit, ("mounts list " . $mntList . " exists")) }');
  L.push(':if ([:len [/container/envs/find where list=$containerName]] > 0) do={ :set audit ($audit, ("envs list " . $containerName . " exists")) }');
  L.push(':if ([:len [/container/find where root-dir=$rootDir name!=$containerName]] > 0) do={ :set audit ($audit, ("FATAL: " . $rootDir . " is used by ANOTHER container")) }');
  L.push(':if ([:len [/container/mounts/find where src=$baseDir list!=$mntList]] > 0) do={ :set audit ($audit, ("FATAL: " . $baseDir . " is mounted by ANOTHER container")) }');
  L.push(':if ($addNat = "yes") do={');
  L.push('  :foreach p in={'+(c.headless?'7402;3306':'80;443;3306;7402')+'} do={');
  L.push('    :if ([:len [/ip/firewall/nat/find where chain=dstnat protocol=tcp dst-address=$whiteIP dst-port=$p action=dst-nat comment!~$tag]] > 0) do={');
  L.push('      :set audit ($audit, ("port " . $p . " on " . $whiteIP . " already NATed by another rule"))');
  L.push('    }');
  L.push('  }');
  L.push('}');
  L.push(':local hasData 0');
  L.push(':do {');
  L.push('  :if ([:len [/file/find where name=($baseDir . "/mysql/mysql")]] > 0) do={ :set hasData 1 }');
  L.push('  :if ([:len [/file/find where name=($baseDir . "/data/MikroBILL.xml")]] > 0) do={ :set hasData 1 }');
  L.push('} on-error={}');
  L.push(':if ([:len $audit] > 0) do={');
  L.push('  :log warning "=== MikroBILL setup blocked: existing artifacts ==="');
  L.push('  :put "=== Existing artifacts: ==="');
  L.push('  :foreach a in=$audit do={ :put ("  - " . $a); :log warning ("  - " . $a) }');
  L.push('  :if ($hasData = 1) do={ :put "  (data on disk will be preserved)" }');
  L.push('  :put "=== Run uninstall.rsc first (data kept), then rerun setup.rsc ==="');
  L.push('  :log warning "Run uninstall.rsc first (data kept), then rerun setup.rsc"');
  L.push('  :error "setup blocked: existing artifacts"');
  L.push('}');
  L.push(':if ($hasData = 1) do={ :log info ("ok: data present in " . $baseDir . " - will be reattached") }');
  L.push('');
  L.push(':log info "--- Install ---"');
  L.push(':do { /file/add name=$baseDir type=directory } on-error={}');
  L.push(':local probe ($baseDir . "/write-probe")');
  L.push(':do {');
  L.push('  /file/add name=$probe contents="ok"');
  L.push('  :local pc [/file/get [find where name=$probe] contents]');
  L.push('  /file/remove [find where name=$probe]');
  L.push('  :if ($pc != "ok") do={ :error "write probe mismatch" }');
  L.push('  :log info "ok: storage is writable"');
  L.push('} on-error={');
  L.push('  :log warning " ! write probe FAILED - check mount/permissions"');
  L.push('  :error "storage not writable"');
  L.push('}');
  L.push('# Installer zip on disk root -> move into data dir (container sees /mikrobill-data/)');
  L.push(':foreach z in=[/file/find where name~"MikroBILL"] do={');
  L.push('  :local zn [/file/get $z name]');
  L.push('  :if ([:pick $zn 0 ([:len $disk] + 1)] = ($disk . "/")) do={');
  L.push('    :if ([:pick $zn ([:len $zn] - 4) [:len $zn]] = ".zip") do={');
  L.push('      :local fn [:pick $zn ([:len $disk] + 1) [:len $zn]]');
  L.push('      :local dst ($baseDir . "/" . $fn)');
  L.push('      :do { /file/set $z name=$dst; :log info ("installer zip moved -> " . $dst) } on-error={ :log warning (" ! cannot move " . $zn) }');
  L.push('    }');
  L.push('  }');
  L.push('}');
  L.push(':do { /tool/fetch url=$entrypointUrl dst-path=($baseDir . "/entrypoint.sh") mode=https } on-error={');
  L.push('  :error "failed to download entrypoint.sh - check internet/DNS"');
  L.push('}');
  L.push('# --- Engine storage: pull/extract on the install disk (internal flash is small) ---');
  L.push('# layer-dir/tmpdir are GLOBAL (/container/config), shared by all containers on this router.');
  L.push('# Layers are content-addressed -> sharing deduplicates, no per-container copies.');
  L.push('# memory-max/swap-max are NOT touched here: limits are per-container, not global.');
  L.push(':do { /file/add name=$globalLayerDir type=directory } on-error={}');
  L.push(':do { /file/add name=$globalTmpDir type=directory } on-error={}');
  L.push(':local curLayer ""');
  L.push(':local curTmp ""');
  L.push(':do { :set curLayer [:tostr [/container/config/get layer-dir]] } on-error={}');
  L.push(':do { :set curTmp [:tostr [/container/config/get tmpdir]] } on-error={}');
  L.push(':local otherContainers [:len [/container/find where name!=$containerName]]');
  L.push('# tmpdir is transient (used only while an image is pulled) - always safe to move');
  L.push(':if ($curTmp != $globalTmpDir) do={');
  L.push('  :do { /container/config/set tmpdir=$globalTmpDir; :log info ("ok: container tmpdir -> " . $globalTmpDir) } on-error={ :log warning " ! cannot set /container/config tmpdir" }');
  L.push('} else={ :log info ("ok: container tmpdir already " . $globalTmpDir) }');
  L.push('# layer-dir is persistent - do not steal it from another app when other containers exist');
  L.push(':if ($curLayer = $globalLayerDir) do={');
  L.push('  :log info ("ok: container layer-dir already " . $globalLayerDir)');
  L.push('} else={');
  L.push('  :if ([:typeof $curLayer] != "str" or $curLayer = "" or $otherContainers = 0) do={');
  L.push('    :do { /container/config/set layer-dir=$globalLayerDir; :log info ("ok: container layer-dir -> " . $globalLayerDir) } on-error={ :log warning " ! cannot set /container/config layer-dir" }');
  L.push('  } else={');
  L.push('    :log warning (" ! layer-dir=" . $curLayer . " belongs to another app (" . $otherContainers . " container(s)) - keeping it")');
  L.push('    :log info "   layers are shared; if that dir sits on internal flash, move it to the install disk by hand"');
  L.push('  }');
  L.push('}');
  L.push('# Network');
  L.push(':do { /interface/veth/add name=$vethName address=("$containerIP/" . $containerMask) gateway=$containerGW } on-error={ :log info " ! veth exists, reusing" }');
  if(c.useBridge){
    L.push(':do { /interface/bridge/port/add bridge=$bridgeName interface=$vethName } on-error={}');
  } else {
    L.push(':do { /ip/address/add address=("$containerGW/" . $containerMask) interface=$vethName } on-error={}');
    L.push(':do { /ip/firewall/nat/add chain=srcnat action=masquerade src-address=("$containerIP/32") comment=($tag . "-snat") } on-error={}');
  }
  L.push(':do { /container/mounts/add list=$mntList src=$baseDir dst="/mikrobill-data" } on-error={}');
  L.push('# Env: domains are env-only (ENABLE_WP/MB_DOMAIN/MB_LK_PREFIX/WEB_URL). No domains.conf.');
  L.push(':do {');
  L.push('  /container/envs/add list=$containerName key="MB_VERSION" value="'+c.mver+'"');
  if(c.db) L.push('  /container/envs/add list=$containerName key="DB_PASSWORD" value="'+rsc(c.db)+'"');
  if(c.admin) L.push('  /container/envs/add list=$containerName key="ADMIN_PASSWORD" value="'+rsc(c.admin)+'"');
  L.push('  /container/envs/add list=$containerName key="ENABLE_WP" value="'+(c.wpen?'1':'0')+'"');
  if(c.headless) L.push('  /container/envs/add list=$containerName key="MB_WEB" value="0"');
  if(c.wpdomain){
    var wd=c.wpdomain.toLowerCase().replace(/^www\./,'');
    L.push('  /container/envs/add list=$containerName key="MB_DOMAIN" value="'+wd+'"');
    if(c.wpen){
      var lk=c.wplkprefix.toLowerCase();
      L.push('  /container/envs/add list=$containerName key="MB_LK_PREFIX" value="'+lk+'"');
      L.push('  /container/envs/add list=$containerName key="WEB_URL" value="https://'+lk+'.'+wd+'"');
    }
  }
  L.push('} on-error={}');
  if(c.wpen){
    L.push('# IMPORTANT: set MikroBILL GUI HTTPS = "external hosting" so core stays passive.');
  } else if(c.wpdomain){
    L.push('# LK-only: core owns ACME via GUI (HTTPS = ACME). Domain goes to installer via MB_DOMAIN.');
  }
  if(!c.db) L.push('# DB password left empty: auto-generated into /mikrobill-data/secrets/db_password');
  if(!c.admin) L.push('# Admin password left empty: auto-generated into /mikrobill-data/secrets/admin_password (login: Admin)');
  L.push('# Container');
  L.push('/container/add remote-image=$dockerImage name=$containerName interface=$vethName envlist=$containerName mountlists=$mntList root-dir=($baseDir . "/container") shm-size=256.0MiB logging=yes start-on-boot=no stop-time=60s entrypoint=/bin/bash cmd=/mikrobill-data/entrypoint.sh');
  L.push(':local totalMem [/system/resource/get total-memory]');
  L.push(':if ($totalMem <= 1073741824) do={');
  L.push('  :do { /container/set [find where name=$containerName] memory-max=512.0MiB memory-high=448.0MiB swap-max=0 } on-error={ :log warning " ! cannot apply per-container memory limits" }');
  L.push('  :log info ("ok: low-RAM router (" . ($totalMem / 1048576) . " MB) - container capped 512M/448M, swap off")');
  L.push('}');
  L.push(':do { /container/start [find where name=$containerName] } on-error={}');
  L.push('# NAT');
  L.push(':if ($addNat = "yes") do={');
  L.push('  :do { /ip/firewall/nat/add chain=dstnat protocol=tcp dst-address=$whiteIP dst-port='+(c.headless?'7402,3306':'80,443,3306,7402')+' action=dst-nat to-addresses=$containerIP comment=($tag . "-nat") } on-error={}');
  L.push('}');
  var bootName=c.name+'-boot';
  var bootSrc=[
    ':local disk "'+c.disk+'"',
    ':local cn "'+c.name+'"',
    ':local waited 0',
    ':while (($waited < 300) and ([:len [/file/find where name=$disk]] = 0)) do={ :delay 5s; :set waited ($waited + 5) }',
    ':if ([:len [/file/find where name=$disk]] = 0) do={',
    '  :log error ("'+bootName+': disk " . $disk . " absent after 300s - container not started")',
    '} else={',
    '  :do {',
    '    :if ([/container/get [find where name=$cn] running] != true) do={',
    '      /container/start [find where name=$cn]',
    '      :log info ("'+bootName+': container started")',
    '    }',
    '  } on-error={ :log warning ("'+bootName+': start failed") }',
    '}'
  ].join('\n').replace(/\$/g,'\\$').replace(/"/g,'\\"');
  L.push('# Boot: container starts via boot script (waits for the disk, up to 300s)');
  L.push(':local bootName ($containerName . "-boot")');
  L.push(':do { /system/scheduler/remove [find where name=$bootName] } on-error={}');
  L.push(':do { /system/script/remove [find where name=$bootName] } on-error={}');
  L.push(':if ($startBoot = "yes") do={');
  L.push('  /system/script/add name=$bootName source="'+bootSrc+'"');
  L.push('  /system/scheduler/add name=$bootName start-time=startup on-event=("/system/script/run " . $bootName)');
  L.push('  :log info ("ok: boot script " . $bootName . " installed (startup, waits for disk)")');
  L.push('}');
  L.push('');
  L.push(':log info "Installation complete!"');
  L.push(':log info "Watch progress: /log print follow where topics~container"');
  if(c.headless){ L.push(':log info ("Admin: Windows client -> " . $containerIP . ":7402 (after the silent install)")'); }
  else { L.push(':log info ("Web: http://" . $containerIP . " (once the silent install finishes)")'); }
  return L.join('\n');
}

/* ===== BLOCK 16: buildUninst ===== */
function buildUninst(c){
  var L=[];
  L.push('# MikroBILL uninstall - config/NAT/veth removed, data kept on disk');
  L.push(':local containerName "'+c.name+'"');
  L.push(':local baseDir "'+c.disk+'/'+c.folder+'"');
  L.push(':local mntList "'+c.name+'-data"');
  L.push(':local tag ("mb-" . $containerName)');
  L.push(':local vethName ("veth-" . $containerName)');
  L.push(':do { /container/stop [find where name=$containerName] } on-error={}');
  L.push(':delay 60s');
  L.push(':do { /container/remove [find where name=$containerName] } on-error={}');
  L.push(':do { /container/envs/remove [find where list=$containerName] } on-error={}');
  L.push(':do { /container/mounts/remove [find where list=$mntList] } on-error={}');
  L.push(':do { /system/scheduler/remove [find where name=($containerName . "-boot")] } on-error={}');
  L.push(':do { /system/script/remove [find where name=($containerName . "-boot")] } on-error={}');
  L.push(':do { /ip/firewall/nat/remove [find where comment~$tag] } on-error={}');
  L.push(':do { /ip/address/remove [find where interface=$vethName] } on-error={}');
  L.push(':do { /interface/bridge/port/remove [find where interface=$vethName] } on-error={}');
  L.push(':do { /interface/veth/remove [find where name=$vethName] } on-error={');
  L.push('  :log warning " ! veth still busy - container not fully stopped, remove by hand:"');
  L.push('  :log info ("   /interface/veth/remove [find where name=" . $vethName . "]")');
  L.push('}');
  L.push(':do { /file/remove [find where name=($baseDir . "/container")] } on-error={}');
  L.push(':log info ("Uninstall complete - data kept in " . $baseDir)');
  L.push('# Global engine storage (/container/config layer-dir/tmpdir, <disk>/layers, <disk>/pull)');
  L.push('# is shared with other containers - intentionally left untouched.');
  L.push('# Wipe data IRREVERSIBLY - run by hand only: /file/remove [find where name=$baseDir]');
  return L.join('\n');
}

/* ===== BLOCK 17: buildDiag =====
Домены из env. :resolve ниже — подсказка на роутере; жёсткий гейт в браузере (BLOCK 20). */
function buildDiag(c){
  var L=[];
  L.push('# ============================================================');
  L.push('# MikroBILL router check - changes nothing, only logs');
  L.push('# ============================================================');
  L.push(':local problems 0');
  L.push(':local disk "'+c.disk+'"');
  L.push(':log info ("RouterOS: " . [/system/resource/get version])');
  L.push(':log info ("Architecture: " . [/system/resource/get architecture-name] . " (multi-arch image)")');
  L.push(':log info ("Cores: " . [/system/resource/get cpu-count] . ", total memory: " . ([/system/resource/get total-memory] / 1024 / 1024) . " MB, free memory: " . ([/system/resource/get free-memory] / 1024 / 1024) . " MB")');
  L.push(':local hasCont false');
  L.push(':do { :if ([:len [/system/package/find where name~"container"]] > 0) do={ :set hasCont true } } on-error={}');
  L.push(':if (!$hasCont) do={ :log warning " ! container package not installed"; :set problems ($problems + 1) } else={ :log info "ok: container package" }');
  L.push(':local curLayer ""');
  L.push(':local curTmp ""');
  L.push(':do { :set curLayer [:tostr [/container/config/get layer-dir]] } on-error={}');
  L.push(':do { :set curTmp [:tostr [/container/config/get tmpdir]] } on-error={}');
  L.push(':if ($curLayer = "") do={ :log warning " ! container layer-dir not set - layers would land on internal flash (setup.rsc sets it)" } else={ :log info ("container layer-dir: " . $curLayer) }');
  L.push(':if ($curTmp = "") do={ :log warning " ! container tmpdir not set - image pull would use internal flash (setup.rsc sets it)" } else={ :log info ("container tmpdir: " . $curTmp) }');
  L.push(':local dmC false; :local dmF false');
  L.push(':do { :set dmC [/system/device-mode/get container] } on-error={}');
  L.push(':do { :set dmF [/system/device-mode/get fetch] } on-error={}');
  L.push(':if (!$dmC || !$dmF) do={');
  L.push('  :log warning " ! device-mode blocks container/fetch. Run:"');
  L.push('  :log info "   /system/device-mode/update container=yes fetch=yes"');
  L.push('  :set problems ($problems + 1)');
  L.push('} else={ :log info "ok: device-mode allows container and fetch" }');
  L.push(':local yr [:tonum [:pick [/system/clock/get date] 0 4]]');
  L.push(':if ([:typeof $yr] = "nil" or $yr < 2024) do={ :log warning (" ! clock says " . [/system/clock/get date]); :set problems ($problems + 1) } else={ :log info "ok: clock looks sane" }');
  L.push(':local dns [/ip/dns/get servers]');
  L.push(':if ([:len $dns] = 0) do={ :log warning " ! no DNS servers"; :set problems ($problems + 1) } else={ :log info ("ok: DNS " . [:tostr $dns]) }');
  L.push(':do { :resolve "raw.githubusercontent.com"; :log info "ok: raw.githubusercontent.com resolves" } on-error={ :log warning " ! cannot resolve raw.githubusercontent.com"; :set problems ($problems + 1) }');
  L.push(':if ([:len [/file/find where name=$disk]] = 0) do={ :log warning (" ! storage " . $disk . " not found"); :set problems ($problems + 1) } else={ :log info ("ok: storage " . $disk . " present") }');
  L.push(':local freeB 0');
  L.push(':do { :set freeB [/disk/get [find where mount-point=$disk] free] } on-error={}');
  var needB=c.wpen?2147483648:1073741824, needGB=c.wpen?'2 GB':'1 GB';
  L.push(':if ($freeB = 0) do={ :log warning (" ! cannot read free space of " . $disk); :set problems ($problems + 1) } else={');
  L.push('  :if ($freeB < '+needB+') do={ :log warning (" ! only " . ($freeB / 1048576) . " MB free on " . $disk . " - need '+needGB+'+"); :set problems ($problems + 1) } else={ :log info ("ok: " . ($freeB / 1048576) . " MB free on " . $disk) }');
  L.push('}');  if(c.useBridge){
  L.push(':if ([:len [/interface/bridge/find where name="'+c.bridge+'"]] = 0) do={ :log warning " ! bridge '+c.bridge+' not found"; :set problems ($problems + 1) } else={ :log info "ok: bridge '+c.bridge+' present" }');
  } else {
  L.push(':log info "ok: routed veth mode - no bridge required"');
  }
  L.push(':local already [:len [/container/find]]');
  L.push(':if ($already > 0) do={ :log info ("Containers already on this router: " . $already) }');
  if(c.headless) L.push(':log info "headless install: web disabled (MB_WEB=0), admin via Windows client on 7402"');
  L.push(':do { :log info ("container limits: memory-max=" . [/container/get [find where name="'+c.name+'"] memory-max] . " swap-max=" . [/container/get [find where name="'+c.name+'"] swap-max]) } on-error={}');
  L.push('');
  L.push(':local biFile "'+c.disk+'/'+c.folder+'/build-info.txt"');
  L.push(':if ([:len [/file/find where name=$biFile]] > 0) do={');
  L.push('  :log info "--- Wrapper build-info (image) ---"');
  L.push('  :do { :put [/file/get [find where name=$biFile] contents] } on-error={ :log warning " ! cannot read build-info.txt" }');
  L.push('} else={ :log info "build-info.txt not found - image older than 1.0.0" }');
  L.push(':local chFile "'+c.disk+'/'+c.folder+'/data/mb_channel"');
  L.push(':local verFile "'+c.disk+'/'+c.folder+'/web/web.ver"');
  L.push(':do { :log info ("MikroBILL channel (runtime): " . [/file/get [find where name=$chFile] contents]) } on-error={}');
  L.push(':do { :log info ("MikroBILL web.ver (runtime): " . [/file/get [find where name=$verFile] contents]) } on-error={}');     
  L.push(':log info "Optional disk benchmark (read-only, ~10 s, loads the disk):"');
  L.push('/disk/test disk='+c.disk+' direction=read pattern=sequential duration=5s block-size=64KiB thread-count=1 entries-to-show=1');
  L.push('/disk/test disk='+c.disk+' direction=read pattern=random duration=5s block-size=4KiB thread-count=1 entries-to-show=1');
  L.push(':log info "How to read: sequential RATE: HDD >= 100 MB/s, SSD/RAID >= 300 MB/s"');
  L.push(':log info "How to read: random 4K IOPS: HDD ~ 100-200, SSD >= 1000 <- what MariaDB feels"');
  L.push(':log info "NEVER use direction=write on a live disk."');
  L.push('');
  if(c.wpen){
    var wd=c.wpdomain.toLowerCase().replace(/^www\./,'');
    var names=[c.wplkprefix.toLowerCase()+'.'+wd,'www.'+wd,wd];
    L.push(':log info "--- WordPress (env-mode) checks ---"');
    names.forEach(function(n){
      L.push(':do { :resolve "'+n+'"; :log info "ok: '+n+' resolves" } on-error={ :log warning " ! '+n+' does not resolve - A record must point to white IP"; :set problems ($problems + 1) }');
    });
    L.push(':local wpFree 0');
    L.push(':do { :set wpFree [/disk/get [find where mount-point=$disk] free] } on-error={}');
    L.push(':if ($wpFree > 0 and $wpFree < 2147483648) do={ :log warning " ! WordPress needs 2 GB+ free"; :set problems ($problems + 1) } else={ :if ($wpFree > 0) do={ :log info "ok: free space for WordPress" } }');
    
  } else if(c.wpdomain){
    var wd2=c.wpdomain.toLowerCase().replace(/^www\./,'');
    L.push(':do { :resolve "'+wd2+'"; :log info "ok: '+wd2+' resolves" } on-error={ :log warning " ! '+wd2+' does not resolve - A record must point to white IP"; :set problems ($problems + 1) }');
  }
  L.push(':if ($problems = 0) do={ :log info "=== Router is ready ===" } else={ :log warning ("=== " . $problems . " thing(s) to fix first ===") }');
  return L.join('\n');
}


window.cfg=cfg; window.validate=validate; window.updateUi=updateUi;
MB.ros = {
  files: function(){
    var c=cfg(), errs=validate(c);
    var warn=errs.length?'# !!! DO NOT RUN: fix the errors listed on the page !!!\n\n':'';
    var blocked=(dnsNames(c).length && dnsVerified[dnsKey(c)]!==true);
    return [
      {name:'setup.rsc', eol:'crlf', text: blocked?t('dnsGatePh'):(warn+buildSetup(c))},
      {name:'uninstall.rsc', eol:'crlf', text: warn+buildUninst(c)},
      {name:'check.rsc', eol:'crlf', text: buildDiag(c)}
    ];
  },
  commands: function(){
    return '# RouterOS 7: перенеси файлы на роутер и выполни\n/import file-name=setup.rsc\n# откат: /import file-name=uninstall.rsc';
  }
};
})();
