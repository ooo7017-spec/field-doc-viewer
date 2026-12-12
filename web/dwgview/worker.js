// 도면 읽기 워커: dwgview.wasm(dwgview.c + LibreDWG)으로 DWG → DWV 바이트
importScripts('dwgview.js');

let modP = null;
function mod() {
  if (!modP) modP = createDwgView();
  return modP;
}

self.onmessage = async (ev) => {
  const { id, bytes } = ev.data;
  try {
    const m = await mod();
    const path = '/in.dwg';
    m.FS.writeFile(path, bytes);
    const out = m._malloc(4);
    const len = m._malloc(4);
    try {
      const rc = m.ccall('dv_export', 'number', ['string', 'number', 'number'], [path, out, len]);
      if (rc !== 0) {
        self.postMessage({ id, rc });
        return;
      }
      const ptr = m.HEAPU32[out >> 2];
      const n = m.HEAPU32[len >> 2];
      const data = m.HEAPU8.slice(ptr, ptr + n);
      m._dv_free(ptr);
      self.postMessage({ id, rc: 0, data }, [data.buffer]);
    } finally {
      m._free(out);
      m._free(len);
      try { m.FS.unlink(path); } catch (_) {}
    }
  } catch (e) {
    // 메모리 부족 등으로 부품이 멈춤 → 앱 쪽에서 워커를 새로 만든다
    self.postMessage({ id, rc: -3, fatal: true, error: '' + (e && e.message ? e.message : e) });
  }
};
