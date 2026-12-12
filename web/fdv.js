// 현장 문서 웹: 브라우저 저장소(IndexedDB)와 도면 읽기(웹 워커 + WebAssembly) 연결.
(function () {
  'use strict';
  var DB = 'fdv-files', ST = 'files', dbp = null;
  function db() {
    if (!dbp) dbp = new Promise(function (res, rej) {
      var r = indexedDB.open(DB, 1);
      r.onupgradeneeded = function () { r.result.createObjectStore(ST); };
      r.onsuccess = function () { res(r.result); };
      r.onerror = function () { dbp = null; rej(r.error); };
    });
    return dbp;
  }
  function run(mode, fn) {
    return db().then(function (d) {
      return new Promise(function (res, rej) {
        var t = d.transaction(ST, mode), req = fn(t.objectStore(ST));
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

  // 첫 화면이 그려지면 "여는 중" 지우기
  window.addEventListener('flutter-first-frame', function () {
    var el = document.getElementById('fdv-loading');
    if (el) el.remove();
  });
})();
