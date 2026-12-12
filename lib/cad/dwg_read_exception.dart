class DwgReadException implements Exception {
  DwgReadException(this.message);
  final String message;
  @override
  String toString() => message;

  /// dv_export 오류 번호 → 사람이 읽는 말
  static DwgReadException fromCode(int rc) => DwgReadException(
      rc == -3 ? '도면이 너무 커서 메모리가 모자라요' : '도면을 읽지 못했어요 (오류 $rc). 손상되었거나 지원하지 않는 형식일 수 있어요.');
}
