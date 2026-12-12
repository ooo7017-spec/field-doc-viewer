import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/file_item.dart';
import '../platform/local_fs.dart';

/// NAS 접속 정보.
class NasSettings {
  NasSettings({
    required this.url,
    required this.user,
    required this.password,
    this.memoFolder = '/현장메모',
    this.convertFolder = '',
  });

  /// 예: https://office-nas.synology.me:5006
  final String url;
  final String user;
  final String password;

  /// 메모 사본을 모아 둘 NAS 폴더
  final String memoFolder;

  /// DWG→PDF 변환 요청을 남길 NAS 폴더 (비우면 각 공유 폴더 맨 위). 예: /서버1/자료
  final String convertFolder;

  bool get isComplete => url.isNotEmpty && user.isNotEmpty;
}

/// 앱 설정과 최근 파일 목록을 기기에 저장한다.
/// 비밀번호는 기기의 보안 저장소(iOS 키체인, 안드로이드 키스토어)에 암호화되어 들어간다.
class AppStore {
  AppStore._(this._prefs);

  static Future<AppStore> load() async =>
      AppStore._(await SharedPreferences.getInstance());

  final SharedPreferences _prefs;
  static const _secure = FlutterSecureStorage();

  static const _kUrl = 'nas.url';
  static const _kUser = 'nas.user';
  static const _kPass = 'nas.password';
  static const _kMemoFolder = 'nas.memoFolder';
  static const _kConvertFolder = 'nas.convertFolder';
  static const _kRecent = 'recent.files';
  static const _maxRecent = 20;

  Future<NasSettings?> readNas() async {
    final url = _prefs.getString(_kUrl);
    final user = _prefs.getString(_kUser);
    if (url == null || user == null) return null;
    final pass = await _secure.read(key: _kPass) ?? '';
    return NasSettings(
      url: url,
      user: user,
      password: pass,
      memoFolder: _prefs.getString(_kMemoFolder) ?? '/현장메모',
      convertFolder: _prefs.getString(_kConvertFolder) ?? '',
    );
  }

  Future<void> saveNas(NasSettings s) async {
    await _prefs.setString(_kUrl, s.url);
    await _prefs.setString(_kUser, s.user);
    await _prefs.setString(_kMemoFolder, s.memoFolder);
    await _prefs.setString(_kConvertFolder, s.convertFolder);
    await _secure.write(key: _kPass, value: s.password);
  }

  Future<void> clearNas() async {
    await _prefs.remove(_kUrl);
    await _prefs.remove(_kUser);
    await _prefs.remove(_kMemoFolder);
    await _secure.delete(key: _kPass);
  }

  List<OpenedDocument> recent() {
    final raw = _prefs.getStringList(_kRecent) ?? const [];
    return raw
        .map((s) {
          try {
            return OpenedDocument.fromJson(jsonDecode(s) as Map<String, dynamic>);
          } catch (_) {
            return null;
          }
        })
        .whereType<OpenedDocument>()
        .toList();
  }

  Future<void> addRecent(OpenedDocument d) async {
    final list = recent()..removeWhere((e) => e.localPath == d.localPath);
    list.insert(0, d);
    final kept = list.take(_maxRecent).toList();
    await _prefs.setStringList(_kRecent, kept.map((e) => jsonEncode(e.toJson())).toList());
    // 웹: 최근 목록에서 빠진 내려받은 파일은 브라우저 저장소에서 지운다 (안드로이드는 아무것도 안 함)
    try {
      await LocalFs.prune(kept.map((e) => e.localPath).toSet());
    } catch (_) {}
  }
}
