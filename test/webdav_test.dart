import 'package:field_doc_viewer/services/webdav.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final dav = WebDavClient(baseUrl: 'https://nas.example.synology.me:5006', user: 'u', password: 'p');

  test('특수문자가 있는 경로를 조각별로 인코딩한다', () {
    final u = dav.uriFor('/프로젝트/A동 #1 [BF]/도면 50%+.pdf');
    expect(u.toString(),
        'https://nas.example.synology.me:5006/%ED%94%84%EB%A1%9C%EC%A0%9D%ED%8A%B8/A%EB%8F%99%20%231%20%5BBF%5D/%EB%8F%84%EB%A9%B4%2050%25%2B.pdf');
    expect(u.fragment, isEmpty, reason: '#이 주소의 끝(조각)으로 잘리면 안 된다');
    expect(dav.uriFor('/a b/').toString(), endsWith('/a%20b/'));
  });

  test('목록에서 자기 자신은 빼고, 이름은 원래 글자로 되돌린다', () {
    const xml = '''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
 <D:response><D:href>/%ED%94%84%EB%A1%9C%EC%A0%9D%ED%8A%B8/A%EB%8F%99%20%231/</D:href>
  <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
 <D:response><D:href>/%ED%94%84%EB%A1%9C%EC%A0%9D%ED%8A%B8/A%EB%8F%99%20%231/%EB%8F%84%EB%A9%B4%20%2B%201.pdf</D:href>
  <D:propstat><D:prop><D:resourcetype/><D:getcontentlength>1234</D:getcontentlength>
  <D:getlastmodified>Wed, 09 Dec 2026 05:10:00 GMT</D:getlastmodified></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
 <D:response><D:href>/%ED%94%84%EB%A1%9C%EC%A0%9D%ED%8A%B8/A%EB%8F%99%20%231/%ED%95%98%EC%9C%84%20%5B2%5D/</D:href>
  <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
</D:multistatus>''';
    final list = dav.parseListing(xml, '/프로젝트/A동 #1/');
    expect(list.map((e) => e.name), ['도면 + 1.pdf', '하위 [2]']);
    expect(list[0].path, '/프로젝트/A동 #1/도면 + 1.pdf');
    expect(list[0].size, 1234);
    expect(list[0].modified, isNotNull);
    expect(list[1].isDir, isTrue);
    expect(list[1].path, '/프로젝트/A동 #1/하위 [2]/');
  });

  test('자기 자신이 첫 줄이 아니어도 빠진다', () {
    const xml = '''<D:multistatus xmlns:D="DAV:">
 <D:response><D:href>/a/b.pdf</D:href><D:propstat><D:prop><D:resourcetype/></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
 <D:response><D:href>/a</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>
</D:multistatus>''';
    expect(dav.parseListing(xml, '/a/').map((e) => e.name), ['b.pdf']);
  });
}
