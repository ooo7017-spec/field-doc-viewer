// 도면 읽기 웹 워커: dwgview.wasm(LibreDWG + dwgview.c)의 dv_export 로 DWG → DWV.
// 화면이 멈추지 않도록 별도 스레드에서 돈다.
importScripts('dwgview.js');
var modP = null;
function mod() {
  if (!modP) modP = createDwgView({ locateFile: function (p) { return p; } });
  return modP;
}
self.onmessage = function (e) {
  var id = e.data.id, bytes = e.data.bytes;
  mod().then(function (M) {
    var path = '/in.dwg', pPath = 0, pOut = 0, pLen = 0;
    try {
      M.FS.writeFile(path, bytes);
      bytes = null;
      pPath = M.stringToNewUTF8(path);
      pOut = M._malloc(4);
      pLen = M._malloc(4);
      var rc = M._dv_export(pPath, pOut, pLen);
      try { M.FS.unlink(path); } catch (x) {}
      if (rc !== 0) { self.postMessage({ id: id, rc: rc }); return; }
      var out = M.HEAPU32[pOut >> 2], len = M.HEAPU32[pLen >> 2];
      var data = M.HEAPU8.slice(out, out + len);
      M._dv_free(out);
      self.postMessage({ id: id, rc: 0, data: data }, [data.buffer]);
    } catch (err) {
      // 메모리 부족 등으로 부품이 망가졌으면 다음 번에 새로 띄운다
      modP = null;
      self.postMessage({ id: id, rc: -100, msg: String(err && err.message || err) });
    } finally {
      try { if (pPath) M._free(pPath); if (pOut) M._free(pOut); if (pLen) M._free(pLen); } catch (x) {}
    }
  }, function (err) {
    modP = null;
    self.postMessage({ id: id, rc: -101, msg: String(err && err.message || err) });
  });
};
