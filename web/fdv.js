// 현장 문서 웹: 브라우저 저장소(IndexedDB)와 도면 읽기(웹 워커 + WebAssembly) 연결.
(function () {
  'use strict';
  var DB = 'fdv-files', ST = 'files', dbp = null;
  function db() {
    if (!dbp) dbp = new Promise(function (res, rej) {
      var r = indexedDB.open(DB, 1);
      r.onupgradeneeded = function () { r.result.createObjectStore(ST); };
      r.onsuccess = function () {
        var d = r.result;
        // 사파리가 저장소 연결을 끊으면(앱을 내렸다 올 때 등) 다음 번에 새로 연다
        d.onclose = function () { dbp = null; };
        d.onversionchange = function () { try { d.close(); } catch (e) {} dbp = null; };
        res(d);
      };
      r.onerror = function () { dbp = null; rej(r.error); };
    });
    return dbp;
  }
  function run(mode, fn) {
    return db().then(function (d) {
      return new Promise(function (res, rej) {
        var t, req;
        try { t = d.transaction(ST, mode); req = fn(t.objectStore(ST)); }
        catch (e) { dbp = null; rej(e); return; }
        t.oncomplete = function () { res(req ? req.result : undefined); };
        t.onerror = t.onabort = function () { rej(t.error); };
      });
    });
  }
  window.fdvStore = {
    get: function (k) { return run('readonly', function (s) { return s.get(k); }).then(function (v) { return v ? new Uint8Array(v) : null; }); },
    put: function (k, v) { var copy = v.slice(); return run('readwrite', function (s) { return s.put(copy.buffer, k); }); },
    del: function (k) { return run('readwrite', function (s) { return s.delete(k); }); },
    keys: function () { return run('readonly', function (s) { return s.getAllKeys(); }).then(function (ks) { return (ks || []).map(String); }); }
  };
  // 저장소가 브라우저에 의해 지워지지 않도록 요청 (홈 화면에 추가하면 대부분 허용)
  try { if (navigator.storage && navigator.storage.persist) navigator.storage.persist(); } catch (e) {}

  var worker = null, seq = 0, waiting = {};
  function getWorker() {
    if (worker) return worker;
    worker = new Worker('dwg/worker.js?v=' + (window.fdvBuild || '1'));
    worker.onmessage = function (e) {
      var m = e.data, cb = waiting[m.id];
      delete waiting[m.id];
      if (cb) cb.res({ rc: m.rc, data: m.data || null, msg: m.msg || null });
    };
    worker.onerror = function (e) {
      var all = waiting; waiting = {};
      try { worker.terminate(); } catch (x) {}
      worker = null;
      Object.keys(all).forEach(function (k) { all[k].res({ rc: -100, data: null, msg: String(e.message || e) }); });
      e.preventDefault && e.preventDefault();
    };
    return worker;
  }
  window.fdvDwg = {
    read: function (bytes) {
      return new Promise(function (res, rej) {
        var id = ++seq;
        waiting[id] = { res: res, rej: rej };
        var copy = bytes.slice();
        getWorker().postMessage({ id: id, bytes: copy }, [copy.buffer]);
      });
    }
  };

  // 메모 사본: 아이폰 공유 시트(파일에 저장, 카톡 등). 버튼을 누른 그 순간에 불러야 한다.
  window.fdvShare = {
    canShareFiles: function () {
      try { return !!(navigator.canShare && navigator.canShare({ files: [new File([''], 'a.pdf', { type: 'application/pdf' })] })); }
      catch (e) { return false; }
    },
    download: function (bytes, name, mime) {
      var url = URL.createObjectURL(new Blob([bytes], { type: mime }));
      var a = document.createElement('a');
      a.href = url; a.download = name; a.style.display = 'none';
      document.body.appendChild(a); a.click(); a.remove();
      setTimeout(function () { URL.revokeObjectURL(url); }, 60000);
    },
    share: function (bytes, name, mime) {
      var f = new File([bytes], name, { type: mime });
      return navigator.share({ files: [f], title: name }).then(function () { return 'ok'; }, function (e) { return e && e.name === 'AbortError' ? 'cancel' : 'error:' + e; });
    }
  };

  // ── 데이터 백업·이사 ─────────────────────────────────────────────
  // 브라우저 저장소는 주소(도메인)마다 따로라서, 주소를 옮기면 설정·메모·최근 파일이 따라가지 않는다.
  // 백업 파일(.fdvbak)로 내보내고 가져오거나, 옛 주소에서 새 주소로 바로 넘겨준다.
  var MAGIC = 'FDVBAK1\n';
  var SECURE = 'FlutterSecureStorage';
  function isPref(k) { return k.indexOf('flutter.') === 0; }
  function isSecret(k) { return k === SECURE || k.indexOf(SECURE + '.') === 0; }
  function pack(withSecrets) {
    var local = {};
    for (var i = 0; i < localStorage.length; i++) {
      var k = localStorage.key(i);
      if (isPref(k) || (withSecrets && isSecret(k))) local[k] = localStorage.getItem(k);
    }
    return window.fdvStore.keys().then(function (keys) {
      return Promise.all(keys.map(function (k) { return window.fdvStore.get(k); })).then(function (vals) {
        var files = [], blobs = [], total = 0;
        keys.forEach(function (k, i) { if (vals[i]) { files.push([k, vals[i].length]); blobs.push(vals[i]); total += vals[i].length; } });
        var head = new TextEncoder().encode(JSON.stringify({ v: 1, from: location.origin, at: new Date().toISOString(), local: local, files: files }));
        var magic = new TextEncoder().encode(MAGIC);
        var out = new Uint8Array(magic.length + 4 + head.length + total), o = 0;
        out.set(magic, o); o += magic.length;
        new DataView(out.buffer).setUint32(o, head.length); o += 4;
        out.set(head, o); o += head.length;
        blobs.forEach(function (b) { out.set(b, o); o += b.length; });
        return out;
      });
    });
  }
  function unpack(bytes) {
    var magic = new TextEncoder().encode(MAGIC);
    for (var i = 0; i < magic.length; i++) if (bytes[i] !== magic[i]) return Promise.reject(new Error('현장 문서 백업 파일이 아니에요.'));
    var o = magic.length, n = new DataView(bytes.buffer, bytes.byteOffset).getUint32(o); o += 4;
    var head = JSON.parse(new TextDecoder().decode(bytes.subarray(o, o + n))); o += n;
    if (!head || head.v !== 1) return Promise.reject(new Error('이 백업 파일은 이 버전에서 읽을 수 없어요.'));
    var jobs = [], count = 0;
    (head.files || []).forEach(function (f) {
      var k = String(f[0]), len = f[1] | 0;
      if (o + len > bytes.length) throw new Error('백업 파일이 손상됐어요.');
      jobs.push(window.fdvStore.put(k, bytes.subarray(o, o + len))); o += len; count++;
    });
    return Promise.all(jobs).then(function () {
      var local = head.local || {};
      Object.keys(local).forEach(function (k) { if (isPref(k) || isSecret(k)) localStorage.setItem(k, local[k]); });
      return JSON.stringify({ files: count, from: head.from || '', at: head.at || '', secrets: Object.keys(local).some(isSecret) });
    });
  }
  function hasData() {
    for (var i = 0; i < localStorage.length; i++) if (isPref(localStorage.key(i))) return Promise.resolve(true);
    return window.fdvStore.keys().then(function (k) { return k.length > 0; }, function () { return false; });
  }

  var site = window.fdvSite || {};
  var here = location.origin;
  var moveTo = '';
  try { if (site.moveTo) moveTo = new URL(site.moveTo).origin; } catch (e) {}
  var trusted = (site.trusted || []).map(function (u) { try { return new URL(u).origin; } catch (e) { return ''; } });

  window.fdvMove = {
    pack: function (withSecrets) { return pack(!!withSecrets); },
    unpack: function (bytes) { return unpack(bytes); },
    reload: function () { location.reload(); }
  };

  // 새 주소 쪽: 옛 주소가 열어 준 창이면 데이터를 받는다 (믿을 수 있는 주소에서 온 것만)
  if (/[?&]fdv-receive\b/.test(location.search) && window.opener) {
    window.addEventListener('message', function (e) {
      var m = e.data;
      if (!m || m.type !== 'fdv-move' || trusted.indexOf(e.origin) < 0 || e.origin === here) return;
      unpack(new Uint8Array(m.bytes)).then(function (r) {
        e.source.postMessage({ type: 'fdv-done', result: r }, e.origin);
        location.replace(location.pathname);
      }, function (err) {
        e.source.postMessage({ type: 'fdv-fail', msg: String(err && err.message || err) }, e.origin);
      });
    });
    trusted.forEach(function (t) { if (t !== here) try { window.opener.postMessage({ type: 'fdv-ready' }, t); } catch (x) {} });
  }

  // 옛 주소 쪽: 새 주소가 정해져 있으면 안내 화면을 띄우고 데이터를 넘겨준다
  if (moveTo && moveTo !== here && !sessionStorage.getItem('fdv.stay')) {
    var target = moveTo + location.pathname;
    hasData().then(function (has) {
      if (!has || localStorage.getItem('fdv.movedTo') === moveTo) { location.replace(target); return; }
      function show() {
        var box = document.createElement('div');
        box.id = 'fdv-move';
        box.setAttribute('style', 'position:fixed;inset:0;z-index:99999;background:#fff;display:flex;align-items:center;justify-content:center;font-family:-apple-system,sans-serif;padding:24px;box-sizing:border-box');
        box.innerHTML = '<div style="max-width:420px;line-height:1.6;color:#1b2733">' +
          '<h2 style="margin:0 0 8px">주소가 바뀌었어요</h2>' +
          '<p style="margin:0 0 16px">새 주소: <b>' + moveTo.replace(/^https?:\/\//, '') + '</b><br>이 기기에 있는 NAS 설정·메모·최근 파일을 새 주소로 옮겨요.</p>' +
          '<button id="fdv-go" style="width:100%;padding:14px;border:0;border-radius:10px;background:#1f5fbf;color:#fff;font-size:16px;font-weight:700">설정·메모 옮기고 새 주소로 가기</button>' +
          '<button id="fdv-file" style="width:100%;padding:12px;margin-top:10px;border:1px solid #c9d3de;border-radius:10px;background:#fff;font-size:15px">백업 파일로 저장하기 (홈 화면 앱용)</button>' +
          '<p id="fdv-msg" style="margin:14px 0 0;font-size:14px;color:#5b6875">홈 화면에 추가해서 쓰던 분은: 백업 파일을 저장한 뒤, 새 주소를 홈 화면에 다시 추가하고 ⚙ 옆 \'백업·이사\'에서 불러오세요.</p>' +
          '<a id="fdv-stay" href="#" style="display:block;margin-top:16px;font-size:13px;color:#5b6875">옛 주소에서 계속 쓰기</a></div>';
        document.body.appendChild(box);
        var msg = document.getElementById('fdv-msg');
        document.getElementById('fdv-stay').onclick = function (ev) { ev.preventDefault(); sessionStorage.setItem('fdv.stay', '1'); box.remove(); };
        document.getElementById('fdv-file').onclick = function () {
          pack(false).then(function (b) {
            var name = '현장문서_백업_' + new Date().toISOString().slice(0, 10) + '.fdvbak';
            var f = new File([b], name, { type: 'application/octet-stream' });
            if (navigator.canShare && navigator.canShare({ files: [f] })) return navigator.share({ files: [f], title: name }).catch(function () {});
            window.fdvShare.download(b, name, 'application/octet-stream');
          });
        };
        document.getElementById('fdv-go').onclick = function () {
          msg.textContent = '새 주소를 여는 중…';
          var w = window.open(moveTo + '/?fdv-receive', '_blank');
          if (!w) { msg.textContent = '새 창이 막혔어요. 백업 파일로 저장해서 옮겨 주세요.'; return; }
          var sent = false;
          window.addEventListener('message', function (e) {
            if (e.origin !== moveTo || e.source !== w || !e.data) return;
            if (e.data.type === 'fdv-ready' && !sent) {
              sent = true;
              msg.textContent = '옮기는 중…';
              pack(true).then(function (b) { w.postMessage({ type: 'fdv-move', bytes: b.buffer }, moveTo, [b.buffer]); });
            } else if (e.data.type === 'fdv-done') {
              localStorage.setItem('fdv.movedTo', moveTo);
              msg.textContent = '다 옮겼어요. 새 주소 창에서 계속 쓰세요.';
            } else if (e.data.type === 'fdv-fail') {
              msg.textContent = '옮기지 못했어요: ' + e.data.msg;
            }
          });
        };
      }
      if (document.body) show(); else document.addEventListener('DOMContentLoaded', show);
    });
  }

  // 첫 화면이 그려지면 "여는 중" 지우기
  // PC 브라우저: 바탕화면·탐색기에서 파일을 끌어다 놓으면 연다
  window.fdvDrop = {
    listen: function (onHover, onFiles) {
      var timer = null, shown = false;
      function hasFiles(e) {
        var t = e.dataTransfer && e.dataTransfer.types;
        return !!t && Array.prototype.indexOf.call(t, 'Files') >= 0;
      }
      function hover(on) {
        if (shown !== on) { shown = on; onHover(on); }
      }
      window.addEventListener('dragover', function (e) {
        if (!hasFiles(e)) return;
        e.preventDefault();
        e.dataTransfer.dropEffect = 'copy';
        hover(true);
        clearTimeout(timer);
        timer = setTimeout(function () { hover(false); }, 200);
      }, true);
      window.addEventListener('drop', function (e) {
        if (!hasFiles(e)) return;
        e.preventDefault();
        clearTimeout(timer);
        hover(false);
        var files = Array.prototype.slice.call(e.dataTransfer.files || []);
        if (!files.length) return;
        Promise.all(files.map(function (f) { return f.arrayBuffer(); })).then(function (bufs) {
          onFiles(files.map(function (f) { return f.name; }), bufs.map(function (b) { return new Uint8Array(b); }));
        });
      }, true);
    }
  };

  window.addEventListener('flutter-first-frame', function () {
    var el = document.getElementById('fdv-loading');
    if (el) el.remove();
  });
})();
