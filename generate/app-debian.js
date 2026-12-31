/* app-debian.js — Debian 13: Docker и native. Генерация самодостаточного mb-setup.sh */
'use strict';
window.MB = window.MB || {};
(function(){
  function q(id){ return document.getElementById(id); }
  function shq(s){ return "'" + String(s).replace(/'/g, "'\\''") + "'"; }

  function cfg(){
    var wp = q('d-wpen').checked;
    var domain = (q('d-domain').value || '').trim().toLowerCase();
    var lk = (q('d-lk').value || 'lk').trim().toLowerCase();
    return {
      target: (MB.state.target === 'native') ? 'native' : 'docker',
      mver: q('d-mver').value || 'stable',
      locale: (q('d-locale').value || '').trim() || 'ru_RU.UTF-8',
      domain: domain,
      wp: wp,
      lk: lk,
      weburl: (wp && domain) ? ('https://' + lk + '.' + domain) : '',
      wpAdmin: (q('d-wpadmin').value || '').trim(),
      adminLogin: (q('d-login').value || '').trim() || 'Admin',
      adminPass: (q('d-pass').value || '').trim()
    };
  }

  function validate(c){
    var e = [];
    if (c.domain && !isDomain(c.domain)) e.push('некорректный домен: ' + c.domain);
    if (c.wp && !c.domain) e.push('для WordPress нужен домен');
    if (c.wp && !isLkPrefix(c.lk)) e.push('префикс ЛК: a-z0-9, 2–20, не www');
    if (!/^[A-Za-z0-9_-]{3,32}$/.test(c.adminLogin)) e.push('логин: 3–32, A-Za-z0-9_-');
    if (!/^[A-Za-z0-9]{12,}$/.test(c.adminPass)) e.push('пароль: минимум 12, только A-Za-z0-9');
    if (c.wpAdmin && !/^[0-9a-fA-F:.\/, ]+$/.test(c.wpAdmin)) e.push('CIDR: только адреса/маски через запятую');
    return e;
  }

  function configLines(c){
    return [
      '# --- MB-CONFIG (сгенерировано; значения в одинарных кавычках) ---',
      'MB_TARGET=' + shq(c.target),
      'MB_VERSION=' + shq(c.mver),
      'MB_LOCALE=' + shq(c.locale),
      'MB_DOMAIN=' + shq(c.domain),
      'ENABLE_WP=' + shq(c.wp ? '1' : '0'),
      'MB_LK_PREFIX=' + shq(c.wp ? c.lk : 'lk'),
      'WEB_URL=' + shq(c.weburl),
      'WP_ADMIN_NETWORKS=' + shq(c.wpAdmin),
      'ADMIN_LOGIN=' + shq(c.adminLogin),
      'ADMIN_PASSWORD=' + shq(c.adminPass),
      'MB_GENERATED=1'
    ];
  }

  function envBlock(c, native){
    var L = [];
    L.push('umask 077');
    L.push('{');
    if (native) {
      L.push("  printf '%s\\n' 'MB_NATIVE=1' 'MB_HOST_NETWORK=1'");
      L.push('  printf \'TZ=%q\\n\' "$HOST_TZ"');
    }
    L.push("  printf 'MB_VERSION=%q\\n' " + shq(c.mver));
    L.push("  printf 'MB_LOCALE=%q\\n' " + shq(c.locale));
    L.push("  printf 'MB_DOMAIN=%q\\n' " + shq(c.domain));
    L.push("  printf 'ENABLE_WP=%q\\n' " + shq(c.wp ? '1' : '0'));
    L.push("  printf 'MB_LK_PREFIX=%q\\n' " + shq(c.wp ? c.lk : 'lk'));
    L.push("  printf 'WEB_URL=%q\\n' " + shq(c.weburl));
    L.push("  printf 'WP_ADMIN_NETWORKS=%q\\n' " + shq(c.wpAdmin));
    L.push("  printf 'ADMIN_LOGIN=%q\\n' " + shq(c.adminLogin));
    L.push("  printf 'ADMIN_PASSWORD=%q\\n' " + shq(c.adminPass));
    L.push('} > "$MARKER"');
    L.push('chmod 600 "$MARKER"');
    return L;
  }

  function pushBody(L, indent, name, text){
    var body = String(text).replace(/\n$/, '').split('\n');
    L.push(indent + "cat > /tmp/" + name + " <<'__MB_BODY__'");
    body.forEach(function(line){ L.push(line); });
    L.push('__MB_BODY__');
    L.push(indent + 'chmod 700 /tmp/' + name);
  }

  function build(c){
    var deployBody = q('src-deploy').textContent;
    var nativeBody = q('src-native').textContent;
    var undeployBody = q('src-undeploy').textContent;
    var undeployNativeBody = q('src-undeploy-native').textContent;

    var L = [];
    L.push('#!/bin/bash');
    L.push('# mb-setup.sh — сгенерировано конфигуратором MikroBILL');
    L.push('# Таргет: ' + (c.target === 'native' ? 'Debian 13 native (systemd)' : 'Debian 13 + Docker'));
    L.push('# Файл самодостаточен: все параметры внутри. Запуск: sudo bash mb-setup.sh');
    L.push('set -u');
    L.push('');
    configLines(c).forEach(function(l){ L.push(l); });
    L.push('');
    L.push('die(){ echo "ОШИБКА: $*" >&2; exit 1; }');
    L.push('warn(){ echo "ВНИМАНИЕ: $*" >&2; }');
    L.push('');
    L.push('# ---------- preflight ----------');
    L.push('[ "$(id -u)" = 0 ] || die "запусти от root: sudo bash mb-setup.sh"');
    L.push('case "$(uname -m)" in x86_64|amd64) ;; *) die "поддерживается только amd64";; esac');
    L.push('if [ -r /etc/os-release ]; then');
    L.push('  ( . /etc/os-release; [ "${ID:-}" = debian ] && [ "${VERSION_ID:-}" = 13 ] ) \\');
    L.push('    || warn "ожидался Debian 13, продолжаю на свой страх"');
    L.push('fi');
    L.push('for p in 80 443 7402 3306; do');
    L.push('  if timeout 2 bash -c "</dev/tcp/127.0.0.1/$p" 2>/dev/null; then warn "порт $p уже занят"; fi');
    L.push('done');
    L.push('');
    L.push('# ---------- живая установка ----------');
    L.push('HAVE_DOCKER=0; HAVE_NATIVE=0');
    L.push('command -v docker >/dev/null 2>&1 && docker inspect mikrobill >/dev/null 2>&1 && HAVE_DOCKER=1');
    L.push('systemctl cat mikrobill.service >/dev/null 2>&1 && HAVE_NATIVE=1');
    L.push('TARGET="$MB_TARGET"');
    L.push('');
    L.push('if [ "$HAVE_NATIVE" = 1 ] && [ "$MB_TARGET" = docker ]; then');
    L.push('  die "обнаружена native-установка: понижение до Docker не поддерживается (даунгрейд MariaDB)"');
    L.push('fi');
    L.push('');
    L.push('if [ "$HAVE_NATIVE" = 1 ]; then');
    L.push('  [ -t 0 ] || die "живая установка: запусти из терминала"');
    L.push('  echo "Обнаружена native-установка MikroBILL."');
    L.push('  read -r -p "1) переустановить 2) удалить [1]: " ans < /dev/tty');
    L.push('  if [ "${ans:-1}" = 2 ]; then');
    L.push('    read -r -p "Удалить данные /mikrobill-data? yes/N: " kd < /dev/tty');
    L.push('    if [ "${kd:-}" = yes ]; then set -- --yes; else set -- --keep-data; fi');
    pushBody(L, '    ', 'mb-undeploy-native.sh', undeployNativeBody);
    L.push('    exec bash /tmp/mb-undeploy-native.sh "$@"');
    L.push('  fi');
    L.push('fi');
    L.push('');
    L.push('if [ "$HAVE_DOCKER" = 1 ]; then');
    L.push('  [ -t 0 ] || die "живая установка: запусти из терминала"');
    L.push('  echo "Обнаружена Docker-установка MikroBILL."');
    L.push('  read -r -p "1) переустановить 2) удалить 3) повысить до native [1]: " ans < /dev/tty');
    L.push('  case "${ans:-1}" in');
    L.push('    2)');
    L.push('      read -r -p "Удалить данные /mikrobill-data? yes/N: " kd < /dev/tty');
    L.push('      if [ "${kd:-}" = yes ]; then set -- --yes; else set -- --keep-data; fi');
    pushBody(L, '      ', 'mb-undeploy.sh', undeployBody);
    L.push('      exec bash /tmp/mb-undeploy.sh "$@"');
    L.push('      ;;');
    L.push('    3)');
    L.push('      read -r -p "Повысить Docker -> native? Данные сохранятся. yes/N: " up < /dev/tty');
    L.push('      [ "${up:-}" = yes ] || die "отменено"');
    L.push('      docker rm -f mikrobill || die "не смог удалить контейнер mikrobill"');
    L.push('      TARGET=native');
    L.push('      ;;');
    L.push('  esac');
    L.push('fi');
    L.push('');
    L.push('# ---------- маркер параметров ----------');
    L.push('HOST_TZ=$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo UTC)');
    L.push('install -d -m 700 /mikrobill-data');
    L.push('if [ "$TARGET" = native ]; then');
    L.push('  MARKER=/mikrobill-data/native.env');
    envBlock(c, true).forEach(function(l){ L.push('  ' + l); });
    L.push('else');
    L.push('  MARKER=/mikrobill-data/deploy.env');
    envBlock(c, false).forEach(function(l){ L.push('  ' + l); });
    L.push('fi');
    L.push('');
    L.push('# ---------- запуск ----------');
    L.push('if [ "$TARGET" = native ]; then');
    pushBody(L, '', 'mb-run.sh', nativeBody);
    L.push('else');
    pushBody(L, '', 'mb-run.sh', deployBody);
    L.push('fi');
    L.push('exec bash /tmp/mb-run.sh');
    return L.join('\n');
  }

  MB.debian = {
    cfg: cfg,
    validate: validate,
    files: function(){
      var c = cfg(), errs = validate(c);
      var warn = errs.length ? '# !!! НЕ ЗАПУСКАТЬ: исправь ошибки на странице !!!\n\n' : '';
      return [{name:'mb-setup.sh', eol:'lf', text: warn + build(c)}];
    },
    commands: function(){
      return [
        '# 1) Скачай mb-setup.sh (кнопка «Скачать» или Gist)',
        '# 2) Запусти от root:',
        'sudo bash mb-setup.sh',
        '',
        '# При живой установке скрипт спросит: переустановить / удалить /',
        '# повысить Docker -> native (обратное понижение не поддерживается).'
      ].join('\n');
    }
  };
})();
