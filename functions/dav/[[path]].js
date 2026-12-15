// NAS 중계 (Cloudflare Pages Functions)
//
// 브라우저는 보안 규칙(CORS) 때문에 다른 주소의 NAS(WebDAV)에 바로 요청할 수 없다.
// 그래서 웹 앱은 같은 주소의 /dav/... 로 요청하고, 여기서 사용자가 설정한 NAS로 그대로 전달한다.
//
// - NAS 주소는 요청마다 X-Fdv-Target 머리글로 온다 (사용자마다 자기 NAS). 코드에 고정된 주소 없음
// - 아이디·비밀번호(Authorization)는 그대로 전달만 하고 어디에도 저장하거나 기록하지 않는다
// - 파일 보기·올리기에 필요한 요청만 통과, 사설·내부 주소로는 보내지 않는다
const METHODS = new Set(['GET', 'HEAD', 'PUT', 'PROPFIND', 'MKCOL', 'DELETE']);
const PASS_REQUEST = ['authorization', 'depth', 'content-type', 'content-length', 'range', 'if-match', 'if-none-match', 'overwrite'];
const PASS_RESPONSE = ['content-type', 'content-length', 'content-range', 'accept-ranges', 'etag', 'last-modified', 'dav'];

function deny(status, message) {
  return new Response(message, { status, headers: { 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'no-store' } });
}

/** 내부망·자기 자신 주소 막기 (주소를 직접 숫자로 쓴 경우) */
export function isBlockedHost(host) {
  const h = host.toLowerCase().replace(/^\[|\]$/g, '');
  if (h === 'localhost' || h.endsWith('.localhost') || h.endsWith('.local') || h.endsWith('.internal') || !h.includes('.') && !h.includes(':')) return true;
  const v4 = h.match(/^(\d+)\.(\d+)\.(\d+)\.(\d+)$/);
  if (v4) {
    const [a, b] = [Number(v4[1]), Number(v4[2])];
    return a === 0 || a === 10 || a === 127 || a >= 224 || (a === 100 && b >= 64 && b <= 127) || (a === 169 && b === 254) ||
      (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 198 && (b === 18 || b === 19));
  }
  if (h.includes(':')) {
    return h === '::' || h === '::1' || h.startsWith('fc') || h.startsWith('fd') || h.startsWith('fe80') || h.startsWith('::ffff:');
  }
  return false;
}

/** X-Fdv-Target 검사 → URL 또는 오류 메시지 */
export function parseTarget(raw) {
  if (!raw) return { error: 'NAS 주소가 없어요' };
  let u;
  try {
    u = new URL(raw);
  } catch (_) {
    return { error: 'NAS 주소 형식이 맞지 않아요' };
  }
  if (u.protocol !== 'https:' && u.protocol !== 'http:') return { error: 'http 또는 https 주소만 쓸 수 있어요' };
  if (u.username || u.password) return { error: '주소에 아이디를 넣지 말아 주세요' };
  if (isBlockedHost(u.hostname)) return { error: '사무실 안에서만 쓰는 주소(내부 IP 등)는 웹 버전에서 연결할 수 없어요. 외부 주소(예: xxx.synology.me)를 넣어 주세요' };
  return { url: u };
}

export async function onRequest({ request }) {
  const method = request.method.toUpperCase();
  if (method === 'OPTIONS') return new Response(null, { status: 204, headers: { allow: [...METHODS].join(', ') } });
  if (!METHODS.has(method)) return deny(405, '지원하지 않는 요청');
  // 다른 사이트가 이 중계를 쓰지 못하게: 같은 주소에서 온 요청만
  const origin = request.headers.get('origin');
  if (origin && origin !== new URL(request.url).origin) return deny(403, '다른 사이트에서 온 요청');
  if (!request.headers.get('authorization')) return deny(401, 'NAS 아이디·비밀번호가 필요해요');
  const t = parseTarget(request.headers.get('x-fdv-target'));
  if (t.error) return deny(400, t.error);

  // 경로는 앱이 조각마다 인코딩해 보낸 그대로 넘긴다 (/dav/ 뒤 부분)
  const raw = new URL(request.url).pathname.replace(/^\/dav\/?/, '');
  if (raw.split('/').some((s) => s === '..' || s === '.')) return deny(400, '잘못된 경로');
  const base = t.url.pathname.replace(/\/+$/, '');
  const dest = `${t.url.protocol}//${t.url.host}${base}/${raw}`;

  const headers = new Headers();
  // 압축하지 말고 원래 크기 그대로 달라고 한다. (압축해서 오면 중계가 자동으로 풀어 주는데,
  // 그때 NAS가 알려 준 길이(content-length)는 압축된 크기라 브라우저가 남은 데이터를 끝없이 기다린다)
  headers.set('accept-encoding', 'identity');
  for (const k of PASS_REQUEST) {
    const v = request.headers.get(k);
    if (v) headers.set(k, v);
  }
  let res;
  try {
    res = await fetch(dest, {
      method,
      headers,
      body: method === 'GET' || method === 'HEAD' ? undefined : request.body,
      redirect: 'manual',
    });
  } catch (e) {
    return deny(502, 'NAS에 연결할 수 없어요: ' + (e && e.message ? e.message : e));
  }
  const out = new Headers({ 'cache-control': 'no-store' });
  // 그래도 압축돼서 왔으면(이미 풀린 상태) 길이가 달라지므로 길이는 넘기지 않는다
  const decoded = !!res.headers.get('content-encoding');
  for (const k of PASS_RESPONSE) {
    if (decoded && k === 'content-length') continue;
    const v = res.headers.get(k);
    if (v) out.set(k, v);
  }
  // 브라우저가 로그인 창을 띄우지 않게 WWW-Authenticate 는 넘기지 않는다
  return new Response(res.body, { status: res.status, headers: out });
}
