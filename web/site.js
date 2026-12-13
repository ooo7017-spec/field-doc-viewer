// 사이트 주소 설정. 배포할 때 GitHub Actions가 이 파일을 새로 써서 넣는다 (.github/workflows/web.yml).
// moveTo: 이 사이트가 다른 주소로 옮겨 갔으면 새 주소. 옛 주소에서 열면 데이터를 넘겨주고 새 주소로 보낸다.
// trusted: 데이터를 넘겨받아도 되는 옛 주소들.
window.fdvSite = {
  moveTo: '',
  trusted: ['https://ecoviewer.pages.dev', 'https://field-doc-viewer.pages.dev']
};
