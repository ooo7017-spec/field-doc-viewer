from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path


class ConvertError(Exception):
    """사용자에게 그대로 보여 줄 수 있는 변환 실패."""


@dataclass
class ConvertOptions:
    color: str = "gray"  # gray(회색조 출력, PC 변환기와 같음) | color | black
    pages: str = "all"  # all(모델+배치) | model | layouts
    timeout: int = 120  # 초


class Engine:
    name = "base"

    def convert(self, src: Path, out_pdf: Path, workdir: Path, opts: ConvertOptions) -> None:
        """src(DWG/DXF)를 out_pdf로 바꾼다. 임시 파일은 workdir 안에만 만든다."""
        raise NotImplementedError

    def version(self) -> str:
        return ""
