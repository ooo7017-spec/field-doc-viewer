import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../services/app_state.dart';
import '../services/app_store.dart';
import '../services/nas_service.dart';

/// NAS 접속 정보 입력 화면.
class NasSettingsScreen extends StatefulWidget {
  const NasSettingsScreen({super.key});

  @override
  State<NasSettingsScreen> createState() => _NasSettingsScreenState();
}

class _NasSettingsScreenState extends State<NasSettingsScreen> {
  final _url = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _memo = TextEditingController(text: '/현장메모');
  final _convert = TextEditingController();
  bool _busy = false;
  bool _hidePass = true;
  bool _direct = false;
  String? _result;
  bool _ok = false;

  @override
  void initState() {
    super.initState();
    AppState.instance.store.readNas().then((s) {
      if (s == null || !mounted) return;
      setState(() {
        _url.text = s.url;
        _user.text = s.user;
        _pass.text = s.password;
        _memo.text = s.memoFolder;
        _convert.text = s.convertFolder;
        _direct = s.direct;
      });
    });
  }

  @override
  void dispose() {
    _url.dispose();
    _user.dispose();
    _pass.dispose();
    _memo.dispose();
    _convert.dispose();
    super.dispose();
  }

  NasSettings _settings() {
    var url = _url.text.trim();
    if (url.isNotEmpty && !url.startsWith('http')) url = 'https://$url';
    var memo = _memo.text.trim();
    if (!memo.startsWith('/')) memo = '/$memo';
    var convert = _convert.text.trim().replaceAll('\\', '/');
    while (convert.endsWith('/')) {
      convert = convert.substring(0, convert.length - 1);
    }
    if (convert.isNotEmpty && !convert.startsWith('/')) convert = '/$convert';
    return NasSettings(url: url, user: _user.text.trim(), password: _pass.text, memoFolder: memo, convertFolder: convert, direct: _direct);
  }

  Future<bool> _test() async {
    final s = _settings();
    if (!s.isComplete) {
      setState(() {
        _ok = false;
        _result = '주소와 아이디를 입력해 주세요.';
      });
      return false;
    }
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      await NasService(s).testConnection();
      setState(() {
        _ok = true;
        _result = '연결에 성공했어요.';
      });
      return true;
    } catch (e) {
      setState(() {
        _ok = false;
        _result = e.toString();
      });
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (!await _test()) return;
    final s = _settings();
    await AppState.instance.store.saveNas(s);
    AppState.instance.nas.value = NasService(s);
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _disconnect() async {
    await AppState.instance.store.clearNas();
    AppState.instance.nas.value = null;
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('NAS 연결')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                TextField(
                  controller: _url,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'NAS 주소',
                    hintText: 'https://이름.synology.me:5006',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _user,
                  autocorrect: false,
                  decoration: const InputDecoration(labelText: '아이디', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _pass,
                  obscureText: _hidePass,
                  decoration: InputDecoration(
                    labelText: '비밀번호',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: _hidePass ? '비밀번호 보기' : '비밀번호 숨기기',
                      icon: Icon(_hidePass ? Icons.visibility : Icons.visibility_off),
                      onPressed: () => setState(() => _hidePass = !_hidePass),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _memo,
                  decoration: const InputDecoration(
                    labelText: '메모 사본 모아둘 폴더',
                    helperText: 'NAS 안의 경로. 없으면 처음 저장할 때 만들어요.',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _convert,
                  decoration: const InputDecoration(
                    labelText: '도면 PDF 변환 요청 폴더 (선택)',
                    hintText: '예: /서버1/자료',
                    helperText: '사무실 PC 변환기 설치 때 알려 준 경로. 비우면 각 공유 폴더 맨 위를 써요.',
                    helperMaxLines: 2,
                    border: OutlineInputBorder(),
                  ),
                ),
                if (kIsWeb) ...[
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _direct,
                    onChanged: (v) => setState(() => _direct = v),
                    title: const Text('중계 없이 직접 연결'),
                    subtitle: Text(
                      _direct
                          ? 'NAS에서 이 사이트 접속(CORS)을 허용해 둔 경우에만 켜세요.'
                          : '웹 버전은 브라우저 보안 규칙 때문에 이 사이트의 중계를 거쳐 NAS에 연결해요. 아이디·비밀번호는 전달만 하고 저장하지 않아요.',
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                if (_result != null)
                  Container(
                    padding: const EdgeInsets.all(12),
                    margin: const EdgeInsets.only(bottom: 16),
                    decoration: BoxDecoration(
                      color: _ok ? const Color(0xFFE6F4EC) : const Color(0xFFFDECEA),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(_result!),
                  ),
                Row(children: [
                  Expanded(
                    child: OutlinedButton(onPressed: _busy ? null : _test, child: const Text('연결 시험')),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: _busy ? null : _save,
                      child: _busy
                          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Text('저장'),
                    ),
                  ),
                ]),
                if (AppState.instance.nas.value != null) ...[
                  const SizedBox(height: 12),
                  TextButton(onPressed: _disconnect, child: const Text('연결 해제')),
                ],
                const SizedBox(height: 28),
                const Text('시놀로지 NAS 준비 (한 번만)', style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                const Text(
                  '1. DSM → 패키지 센터에서 "WebDAV Server" 설치\n'
                  '2. WebDAV Server 열기 → HTTPS 사용(포트 5006) 체크\n'
                  '3. 제어판 → 외부 액세스 → DDNS에서 synology.me 주소 만들기\n'
                  '4. 제어판 → 보안 → 인증서에서 Let\'s Encrypt 인증서 발급\n'
                  '5. 공유기에서 5006 포트를 NAS로 연결(포트포워딩)\n\n'
                  '위 주소 칸에는 https://만든주소.synology.me:5006 을 넣으세요.',
                  style: TextStyle(height: 1.6, color: Color(0xFF3D4A57)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
