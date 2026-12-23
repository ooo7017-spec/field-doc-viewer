// 해설서 묶음(.fdvman) 안의 자료. 만드는 쪽은 manual-converter/convert.py.

/// 해설서 한 판(버전)의 정보 (manifest.json).
class ManualInfo {
  ManualInfo({
    required this.id,
    required this.name,
    required this.edition,
    this.publisher = '',
    this.note = '',
    this.source = '',
    this.pages = 0,
    this.pageOffset = 0,
    this.hasPdf = false,
    this.sections = 0,
    this.figures = 0,
    this.createdAt = '',
  });

  /// 해설서 종류 (energy, bf, gseed …). 같은 id 는 같은 해설서의 다른 판
  final String id;
  final String name;

  /// 판 이름 (예: 2024). 같은 해설서 안에서 판을 고르는 기준
  final String edition;
  final String publisher;
  final String note;
  final String source;
  final int pages;
  final int pageOffset;
  final bool hasPdf;
  final int sections;
  final int figures;
  final String createdAt;

  String get key => '$id/$edition';
  String get label => '$name ($edition)';

  factory ManualInfo.fromJson(Map<String, dynamic> j) => ManualInfo(
        id: j['id'] as String,
        name: j['name'] as String? ?? j['id'] as String,
        edition: '${j['edition'] ?? ''}',
        publisher: j['publisher'] as String? ?? '',
        note: j['note'] as String? ?? '',
        source: j['source'] as String? ?? '',
        pages: (j['pages'] as num?)?.toInt() ?? 0,
        pageOffset: (j['pageOffset'] as num?)?.toInt() ?? 0,
        hasPdf: j['hasPdf'] as bool? ?? false,
        sections: (j['sections'] as num?)?.toInt() ?? 0,
        figures: (j['figures'] as num?)?.toInt() ?? 0,
        createdAt: j['createdAt'] as String? ?? '',
      );
}

/// 절(조항) 하나.
class ManualSection {
  ManualSection({
    required this.index,
    required this.level,
    required this.no,
    required this.title,
    required this.path,
    required this.page,
    required this.pdfPage,
    required this.text,
    required this.figs,
  });

  final int index;
  final int level;

  /// 번호 (예: 제6조, 1.1.2). 없을 수 있음
  final String no;
  final String title;

  /// 상위 장·절 (예: [제2장 의무사항, 제1절 건축부문])
  final List<String> path;

  /// 원문 쪽 번호
  final int page;

  /// PDF 쪽 번호 (1부터, 원본 열 때)
  final int pdfPage;

  /// 본문. 그림 자리는 한 줄에 ⟦fig:ID⟧
  final String text;
  final List<String> figs;

  String get heading => [no, title].where((s) => s.isNotEmpty).join(' ');

  /// 본문에서 그림 표시를 뺀 순수 글
  String get plainText => text.replaceAll(figMark, '').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();

  static final figMark = RegExp(r'⟦fig:([^⟧]+)⟧');

  factory ManualSection.fromJson(Map<String, dynamic> j) => ManualSection(
        index: (j['i'] as num).toInt(),
        level: (j['level'] as num?)?.toInt() ?? 0,
        no: j['no'] as String? ?? '',
        title: j['title'] as String? ?? '',
        path: [for (final p in (j['path'] as List? ?? const [])) '$p'],
        page: (j['page'] as num?)?.toInt() ?? 0,
        pdfPage: (j['pdfPage'] as num?)?.toInt() ?? 1,
        text: j['text'] as String? ?? '',
        figs: [for (final f in (j['figs'] as List? ?? const [])) '$f'],
      );
}

/// 그림·표 하나.
class ManualFigure {
  ManualFigure({
    required this.id,
    required this.kind,
    required this.file,
    required this.page,
    this.pdfPage = 0,
    required this.caption,
    required this.text,
    required this.table,
    required this.width,
    required this.height,
    this.section,
  });

  final String id;

  /// figure | table | page(스캔 쪽 전체)
  final String kind;

  /// 묶음 안 경로 (img/…)
  final String file;
  final int page;

  /// PDF 쪽 (1부터)
  final int pdfPage;
  final String caption;

  /// 그림 안 글자 (검색용)
  final String text;

  /// 표일 때 칸을 " | " 로 이은 글
  final String table;
  final int width, height;
  final int? section;

  String get label => caption.isNotEmpty ? caption : (kind == 'table' ? '표 ($page쪽)' : '그림 ($page쪽)');

  factory ManualFigure.fromJson(Map<String, dynamic> j) => ManualFigure(
        id: j['id'] as String,
        kind: j['kind'] as String? ?? 'figure',
        file: j['file'] as String,
        page: (j['page'] as num?)?.toInt() ?? 0,
        pdfPage: (j['pdfPage'] as num?)?.toInt() ?? 0,
        caption: j['caption'] as String? ?? '',
        text: j['text'] as String? ?? '',
        table: j['table'] as String? ?? '',
        width: (j['w'] as num?)?.toInt() ?? 0,
        height: (j['h'] as num?)?.toInt() ?? 0,
        section: (j['section'] as num?)?.toInt(),
      );
}

/// 메모에 남기는 해설서 출처. 누르면 그 해설서의 그 쪽을 연다.
class ManualRef {
  ManualRef({
    required this.id,
    required this.edition,
    required this.name,
    required this.section,
    required this.heading,
    required this.page,
    required this.pdfPage,
  });

  final String id, edition, name;

  /// 절 번호(목록 안 순서)와 제목
  final int section;
  final String heading;

  /// 원문 쪽, PDF 쪽
  final int page, pdfPage;

  /// 짧은 표시 (예: BF 인증 해설서(2019) · 45쪽)
  String get label => '$name($edition) · $page쪽';

  Map<String, dynamic> toJson() =>
      {'id': id, 'e': edition, 'n': name, 's': section, 'h': heading, 'p': page, 'pp': pdfPage};

  factory ManualRef.fromJson(Map<String, dynamic> j) => ManualRef(
        id: j['id'] as String? ?? '',
        edition: j['e'] as String? ?? '',
        name: j['n'] as String? ?? '',
        section: (j['s'] as num?)?.toInt() ?? 0,
        heading: j['h'] as String? ?? '',
        page: (j['p'] as num?)?.toInt() ?? 0,
        pdfPage: (j['pp'] as num?)?.toInt() ?? 1,
      );

  static List<ManualRef> listFrom(Object? j) =>
      [for (final e in (j as List? ?? const [])) ManualRef.fromJson(e as Map<String, dynamic>)];
}

/// 메모에 넣을 해설서 조각 (글 또는 그림 + 출처).
class ManualClip {
  ManualClip({required this.text, required this.ref, this.imagePath});

  /// 메모에 들어갈 글 (사용자가 고른 글. 비어 있을 수 있음)
  final String text;

  /// 출처
  final ManualRef ref;

  /// 그림 파일 (기기 안 전체 경로). 글만 넣을 때는 null
  final String? imagePath;

  /// 출처를 따로 달 수 없는 곳(글자 메모)에 넣을 글: 본문 + 출처 한 줄
  String get textWithSource => text.trim().isEmpty ? '[${ref.label}]' : '${text.trim()}\n— ${ref.label}';
}

/// 검색 결과 한 줄.
class ManualHit {
  ManualHit({required this.manual, required this.section, required this.score, required this.snippet, this.figure});

  final ManualInfo manual;
  final ManualSection section;
  final double score;

  /// 찾은 낱말 둘레 글
  final String snippet;

  /// 그림 설명·그림 안 글자에서 찾았을 때 그 그림
  final ManualFigure? figure;
}
