#!/usr/bin/env node
/* Проверка генератора: синтаксис JS, синхронизация встроенных тел, рендер + bash -n. */
'use strict';
const fs = require('fs'), path = require('path'), vm = require('vm'), cp = require('child_process');
const os = require('os');
const root = path.resolve(__dirname, '..');
const gen = path.join(root, 'generate');
let fail = 0;
const ok = m => console.log('ok: ' + m);
const err = m => { console.error('FAIL: ' + m); fail++; };

/* 1. Синтаксис JS */
for (const f of ['app-common.js', 'app-ros.js', 'app-debian.js']) {
  try {
    cp.execFileSync(process.execPath, ['--check', path.join(gen, f)], { stdio: 'pipe' });
    ok('node --check ' + f);
  } catch (e) { err('node --check ' + f + ': ' + e.stderr); }
}

/* 2. Встроенные тела = файлы репо */
const html = fs.readFileSync(path.join(gen, 'index.html'), 'utf8');
const map = {
  'src-deploy': 'deploy.sh',
  'src-native': 'deploy-native.sh',
  'src-undeploy': 'undeploy.sh',
  'src-undeploy-native': 'undeploy-native.sh'
};
for (const [id, file] of Object.entries(map)) {
  const m = html.match(new RegExp('<script type="text/plain" id="' + id + '">\\n?([\\s\\S]*?)\\n</script>'));
  if (!m) { err('нет блока ' + id); continue; }
  const disk = fs.readFileSync(path.join(root, file), 'utf8').replace(/\n$/, '');
  if (m[1].replace(/\n$/, '') !== disk) err('встроенное тело ' + id + ' отличается от ' + file);
  else ok('sync ' + id + ' == ' + file);
}

/* 3. Рендер mb-setup.sh + bash -n */
const vals = {
  'd-mver': 'stable', 'd-locale': 'ru_RU.UTF-8', 'd-domain': '', 'd-wpen': { checked: false },
  'd-lk': 'lk', 'd-wpadmin': '', 'd-login': 'Admin', 'd-pass': 'Abcdef1234567890Abcd',
  'storage': 'disk1', 'folder': 'mikrobill', 'cname': 'mikrobill', 'usebridge': { checked: true },
  'bridge': 'bridge', 'ip': '192.168.88.10', 'mask': '24', 'gw': '192.168.88.1', 'whiteip': '',
  'dbpass': '', 'adminpass': '', 'nat': { checked: true }, 'boot': { checked: true },
  'wpen': { checked: false }, 'wpdomain': '', 'wplkprefix': 'lk', 'wplkcustom': ''
};
global.window = global;
global.document = {
  getElementById: id => {
    const v = vals[id];
    if (v === undefined) return { value: '', checked: false, style: {}, textContent: '' };
    return typeof v === 'object' ? Object.assign({ value: '' }, v, { style: {} }) : { value: v, checked: false, style: {} };
  },
  querySelectorAll: () => [],
  addEventListener: () => {}
};
for (const f of ['app-common.js', 'app-ros.js', 'app-debian.js']) {
  vm.runInThisContext(fs.readFileSync(path.join(gen, f), 'utf8'), { filename: f });
}
for (const t of ['docker', 'native']) {
  MB.state.target = t;
  const text = MB.debian.files()[0].text;
  const tmp = path.join(os.tmpdir(), 'mb-setup-' + t + '.sh');
  fs.writeFileSync(tmp, text);
  try {
    cp.execFileSync('bash', ['-n', tmp], { stdio: 'pipe' });
    ok('bash -n mb-setup.sh (' + t + ')');
  } catch (e) { err('bash -n ' + t + ': ' + e.stderr); }
}
MB.state.target = 'ros';
const ros = MB.ros.files();
if (ros.length !== 3) err('ROS files != 3');
for (const f of ros) {
  if (f.eol !== 'crlf') err('ROS ' + f.name + ' не CRLF');
  if (!f.text.length) err('ROS ' + f.name + ' пуст');
}
ok('ROS files: ' + ros.map(f => f.name).join(', '));
process.exit(fail ? 1 : 0);
