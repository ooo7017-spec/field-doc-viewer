# 현장문서 CAD→PDF 변환 서버 (시험용, 무료 엔진)
# 1단계: GNU LibreDWG(dwg2dxf) 빌드 — 앱(native/libredwg)과 같은 버전으로 고정
FROM ubuntu:24.04 AS ldwg
ARG LIBREDWG_COMMIT=0e37212ebdb04750bedddb14907e874b15d68444
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      ca-certificates git build-essential autoconf automake libtool pkg-config texinfo python3 \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
RUN git clone --filter=blob:none https://github.com/LibreDWG/libredwg.git . \
    && git checkout "$LIBREDWG_COMMIT" \
    && git submodule update --init --depth 1
RUN sh autogen.sh \
    && ./configure --prefix=/opt/libredwg --disable-bindings --disable-docs --disable-werror --disable-static \
    && make -j2 -C src \
    && make -j2 -C programs dwg2dxf \
    && make -C src install \
    && install -m 755 programs/.libs/dwg2dxf /opt/libredwg/bin/dwg2dxf 2>/dev/null \
       || install -m 755 programs/dwg2dxf /opt/libredwg/bin/dwg2dxf

# 2단계: 실행 이미지 (파이썬 + 나눔 글꼴)
FROM ubuntu:24.04
RUN apt-get update && apt-get install -y --no-install-recommends \
      python3 python3-venv fonts-nanum ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && python3 -m venv /opt/venv
COPY --from=ldwg /opt/libredwg /opt/libredwg
ENV PATH=/opt/venv/bin:/opt/libredwg/bin:$PATH \
    LD_LIBRARY_PATH=/opt/libredwg/lib \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    CAD_ENGINE=libredwg \
    MAX_UPLOAD_MB=30
WORKDIR /srv
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app ./app
RUN dwg2dxf --version
RUN useradd -m conv && mkdir -p /tmp/cad-jobs && chown conv /tmp/cad-jobs
USER conv
# ezdxf 글꼴 목록을 미리 만들어 둠(첫 변환이 느려지지 않게)
RUN python -c "from ezdxf.fonts import fonts; fonts.build_system_font_cache()"
EXPOSE 8000
CMD ["sh", "-c", "uvicorn app.main:app --host 0.0.0.0 --port ${PORT:-8000} --proxy-headers --forwarded-allow-ips='*'"]
