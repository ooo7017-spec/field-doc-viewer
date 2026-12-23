from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path


class ConvertError(Exception):
    """사용자에게 그대로 보여 줄 수 있는 변환 실패."""


@dataclass
class ConvertOptions:
    color: str = "gray"  # gray(회색조 출력, PC 변환기와 같음) | color | black
    pages: str = "auto"  # auto(PC 변환기 규칙) | model | layouts | all
    timeout: int = 120  # 초


@dataclass
class ConvertResult:
    pages: list = field(default_factory=list)  # [{"label": "도곽 01", "paper": "A1 1/100"}, ...]
    mode: str = ""  # layouts | frames | whole
    xrefs: list = field(default_factory=list)  # 찾아서 넣은 외부참조 파일 이름
    missing_xrefs: list = field(default_factory=list)  # 못 찾은 외부참조 이름
    fonts_replaced: list = field(default_factory=list)  # 서버에 없어 나눔고딕으로 바꾼 글꼴


class Engine:
    name = "base"

    def convert(self, src: Path, files_dir: Path, out_pdf: Path, workdir: Path, opts: ConvertOptions) -> ConvertResult:
        """src(DWG/DXF)를 out_pdf로 바꾼다.

        files_dir: 함께 올린 외부참조 파일들(이름으로 찾음). 임시 파일은 workdir 안에만 만든다.
        """
        raise NotImplementedError

    def version(self) -> str:
        return ""
