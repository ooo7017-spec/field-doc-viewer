import 'dart:typed_data';

class FileDrop {
  static void listen({
    required void Function(bool hovering) onHover,
    required void Function(List<(String, Uint8List)> files) onFiles,
  }) {}
}
