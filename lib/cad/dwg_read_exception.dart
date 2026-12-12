class DwgReadException implements Exception {
  DwgReadException(this.message);
  final String message;
  @override
  String toString() => message;
}
