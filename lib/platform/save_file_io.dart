import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

/// 저장했으면 true, 사용자가 취소했으면 false.
Future<bool> saveFileToDevice(Uint8List bytes, String fileName, String mimeType) async {
  final uri = await FilePicker.saveFile(
    fileName: fileName,
    bytes: bytes,
    mimeType: mimeType,
    dialogTitle: '메모 사본 저장',
  );
  return uri != null;
}

const saveToDeviceHint = '저장할 위치를 직접 고르기';
