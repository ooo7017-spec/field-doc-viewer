import 'package:path/path.dart' as p;

/// 파일 종류 분류.
enum DocKind { pdf, image, text, dwg, hwp, excel, ppt, word, other }

DocKind kindOf(String name) {
  switch (p.extension(name).toLowerCase()) {
    case '.pdf':
      return DocKind.pdf;
    case '.jpg':
    case '.jpeg':
    case '.png':
    case '.webp':
    case '.gif':
    case '.bmp':
    case '.heic':
    case '.heif':
    case '.tif':
    case '.tiff':
      return DocKind.image;
    case '.txt':
    case '.csv':
    case '.log':
    case '.md':
    case '.ini':
    case '.json':
    case '.xml':
    case '.lsp':
    case '.scr':
      return DocKind.text;
    case '.dwg':
    case '.dxf':
      return DocKind.dwg;
    case '.hwp':
    case '.hwpx':
      return DocKind.hwp;
    case '.xls':
    case '.xlsx':
      return DocKind.excel;
    case '.ppt':
    case '.pptx':
      return DocKind.ppt;
    case '.doc':
    case '.docx':
      return DocKind.word;
    default:
      return DocKind.other;
  }
}

String kindLabel(DocKind k) => switch (k) {
      DocKind.pdf => 'PDF',
      DocKind.image => 'IMG',
      DocKind.text => 'TXT',
      DocKind.dwg => 'DWG',
      DocKind.hwp => 'HWP',
      DocKind.excel => 'XLS',
      DocKind.ppt => 'PPT',
      DocKind.word => 'DOC',
      DocKind.other => '기타',
    };

/// NAS 목록에 보이는 항목.
class RemoteEntry {
  RemoteEntry({
    required this.name,
    required this.path,
    required this.isDir,
    this.size,
    this.modified,
  });

  final String name;
  final String path;
  final bool isDir;
  final int? size;
  final DateTime? modified;

  DocKind get kind => kindOf(name);
}

/// 뷰어로 여는 문서 정보.
class OpenedDocument {
  OpenedDocument({
    required this.localPath,
    required this.displayName,
    this.remotePath,
  });

  /// 기기에 내려받은(또는 기기에 있는) 파일 경로
  final String localPath;

  /// 화면에 보여줄 이름 (원본 파일 이름)
  final String displayName;

  /// NAS에서 연 경우 원본의 NAS 경로
  final String? remotePath;

  bool get fromNas => remotePath != null;
  DocKind get kind => kindOf(localPath);

  Map<String, dynamic> toJson() =>
      {'localPath': localPath, 'displayName': displayName, 'remotePath': remotePath};

  factory OpenedDocument.fromJson(Map<String, dynamic> j) => OpenedDocument(
        localPath: j['localPath'] as String,
        displayName: j['displayName'] as String,
        remotePath: j['remotePath'] as String?,
      );
}
