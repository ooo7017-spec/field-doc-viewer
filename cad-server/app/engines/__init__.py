"""변환 엔진 모음.

서버(main.py)는 엔진의 convert() 하나만 부른다. 엔진을 바꾸려면
여기 ENGINES에 새 클래스를 넣고 환경변수 CAD_ENGINE으로 고르면 된다.
(예: 나중에 유료 ODA 엔진을 넣을 때 OdaEngine을 추가)
"""
from __future__ import annotations

import os

from .base import ConvertError, ConvertOptions, Engine
from .libredwg import LibreDwgEngine

ENGINES: dict[str, type[Engine]] = {
    "libredwg": LibreDwgEngine,
}


def get_engine() -> Engine:
    name = os.environ.get("CAD_ENGINE", "libredwg").strip().lower()
    if name not in ENGINES:
        raise RuntimeError(f"알 수 없는 CAD_ENGINE: {name} (가능: {', '.join(ENGINES)})")
    return ENGINES[name]()


__all__ = ["ConvertError", "ConvertOptions", "Engine", "get_engine"]
