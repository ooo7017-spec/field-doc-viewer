// 앱(Dart) → 도면 읽기 워커 연결. Dart에서 fieldDocDwg.exportDwg(Uint8Array) 호출
(function () {
  let worker = null;
  let seq = 0;
  const waiting = new Map();

  function getWorker() {
    if (worker) return worker;
    worker = new Worker('dwgview/worker.js');
    worker.onmessage = (ev) => {
      const r = ev.data;
      const w = waiting.get(r.id);
      if (!w) return;
      waiting.delete(r.id);
      if (r.fatal) {
        // 멈춘 부품은 버리고 다음엔 새로
        try { worker.terminate(); } catch (_) {}
        worker = null;
        for (const [, other] of waiting) other({ rc: -1, error: '도면 읽기 부품이 멈췄어요. 다시 열어 주세요.' });
        waiting.clear();
        w({ rc: r.rc, error: r.rc === -3 ? '도면이 너무 커서 메모리가 모자라요' : '도면 읽기 중 오류: ' + r.error });
        return;
      }
      w({ rc: r.rc, data: r.data || null });
    };
    worker.onerror = (e) => {
      const msg = '도면 읽기 부품을 불러오지 못했어요 (' + (e.message || '알 수 없는 오류') + ')';
      for (const [, w] of waiting) w({ rc: -1, error: msg });
      waiting.clear();
      worker = null;
    };
    return worker;
  }

  window.fieldDocDwg = {
    exportDwg(bytes) {
      return new Promise((resolve) => {
        const id = ++seq;
        waiting.set(id, resolve);
        // 복사본을 넘긴다 (앱 쪽 바이트는 그대로 둠)
        getWorker().postMessage({ id, bytes: bytes.slice() });
      });
    },
  };
})();
