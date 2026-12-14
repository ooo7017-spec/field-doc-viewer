import 'dart:typed_data';

class SiteBackupResult {
  const SiteBackupResult(this.files, this.from, this.hadPassword);
  final int files;
  final String from;
  final bool hadPassword;
}

class SiteBackup {
  static const bool supported = false;
  static Future<Uint8List> pack({bool withPassword = false}) => throw UnsupportedError('웹 전용');
  static Future<SiteBackupResult> unpack(Uint8List bytes) => throw UnsupportedError('웹 전용');
  static void reload() {}
}
