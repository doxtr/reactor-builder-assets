# ==========================================
# STAGE 1: Builder (Compiling & Downloading)
# ==========================================
# Fonts are no longer built here; they live in a dedicated fonts image
# (see Dockerfile.fonts) and are imported directly by the runtime image.
ARG BASE_IMAGE=ubuntu:26.04
FROM ${BASE_IMAGE} AS builder
LABEL maintainer="Jens Frey <jens.frey@coffeecrew.org>" Version="2026-12-09"

ENV DEBIAN_FRONTEND=noninteractive

ARG APT_MIRROR=""
ARG APT_SECURITY_MIRROR=""
ARG APT_PROXY=""

# Check for releases at https://github.com/jgraph/drawio-desktop/releases
ARG DRAWIO_VER=32.8.0

# Check for releases at https://github.com/plantuml/plantuml/releases
ARG PLANTUML_VER=1.2026.10

# Check releases at https://github.com/gohugoio/hugo/releases
ARG HUGO_VER=0.172.0

# Check releases at https://github.com/sass/dart-sass/releases
ARG DARTSASS_VER=1.109.0

# Install only the tools needed to build the venv and download assets
RUN set -eu; \
    _apt_configured=0; \
    _apt_host() { printf '%s' "$1" | sed -E 's#^[a-zA-Z]+://##; s#/.*$##; s#^.*@##; s#^\[##; s#\](:[0-9]+)?$##; s#:[0-9]+$##'; }; \
    if [ -n "${APT_MIRROR:-}" ]; then \
      _m="${APT_MIRROR%/}"; _s="${APT_SECURITY_MIRROR:-}"; _s="${_s%/}"; \
      if [ -f /etc/apt/sources.list.d/ubuntu.sources ]; then \
        cp /etc/apt/sources.list.d/ubuntu.sources /etc/apt/sources.list.d/.ubuntu.sources.orig; \
        awk -v mirror="$_m" -v sec="$_s" 'function flush(n,i,is_sec,l){if(buf=="")return; n=split(buf,l,"\n"); is_sec=0; for(i=1;i<=n;i++){if(l[i]~/^Suites:.*-security([ \t]|$)/)is_sec=1} for(i=1;i<=n;i++){if(l[i]~/^URIs:[ \t]*/){if(is_sec && sec!=""){l[i]="URIs: " sec "/"} else if(!is_sec){l[i]="URIs: " mirror "/"}} print l[i]} buf=""} /^[ \t]*$/{flush(); print $0; next} {buf=(buf==""?$0:buf "\n" $0)} END{flush()}' \
          /etc/apt/sources.list.d/.ubuntu.sources.orig > /etc/apt/sources.list.d/ubuntu.sources; \
      fi; \
      if [ -f /etc/apt/sources.list ]; then \
        cp /etc/apt/sources.list /etc/apt/.sources.list.orig; \
        awk -v mirror="$_m" -v sec="$_s" '/^[ \t]*deb(-src)?[ \t]+/{is_sec=($0~/-security([ \t]|$)/); t=""; if(is_sec && sec!="") t=sec "/"; else if(!is_sec) t=mirror "/"; if(t!=""){for(i=1;i<=NF;i++){if($i~/^https?:\/\//){$i=t; break}}}} {print}' \
          /etc/apt/.sources.list.orig > /etc/apt/sources.list; \
      fi; \
      _hm="$(_apt_host "$_m")"; \
      { \
        printf 'Acquire::http::Proxy::%s "DIRECT";\n' "$_hm"; \
        printf 'Acquire::https::Proxy::%s "DIRECT";\n' "$_hm"; \
        case "$_m" in https://*) printf 'Acquire::https::%s::Verify-Peer "false";\nAcquire::https::%s::Verify-Host "false";\n' "$_hm" "$_hm" ;; esac; \
        if [ -n "$_s" ]; then \
          _hs="$(_apt_host "$_s")"; \
          if [ "$_hs" != "$_hm" ]; then \
            printf 'Acquire::http::Proxy::%s "DIRECT";\n' "$_hs"; \
            printf 'Acquire::https::Proxy::%s "DIRECT";\n' "$_hs"; \
          fi; \
          case "$_s" in https://*) if [ "$_hs" != "$_hm" ] || [ "${_m#https://}" = "$_m" ]; then printf 'Acquire::https::%s::Verify-Peer "false";\nAcquire::https::%s::Verify-Host "false";\n' "$_hs" "$_hs"; fi ;; esac; \
        fi; \
      } > /etc/apt/apt.conf.d/99doxtr-local-apt; \
      _apt_configured=1; \
    elif [ -n "${APT_PROXY:-}" ]; then \
      { \
        printf 'Acquire::http::Proxy "%s";\n' "${APT_PROXY}"; \
        printf 'Acquire::https::Proxy "%s";\n' "${HTTPS_PROXY:-DIRECT}"; \
      } > /etc/apt/apt.conf.d/99doxtr-local-apt; \
      _apt_configured=1; \
    fi; \
    if [ "$_apt_configured" -eq 1 ]; then \
      if ! apt-get update -o Acquire::http::Timeout=10 -o Acquire::https::Timeout=10 -o Acquire::Retries=1; then \
        echo "WARNING: Local APT config failed in container; falling back to upstream mirrors" >&2; \
        if [ -f /etc/apt/sources.list.d/.ubuntu.sources.orig ]; then mv /etc/apt/sources.list.d/.ubuntu.sources.orig /etc/apt/sources.list.d/ubuntu.sources; fi; \
        if [ -f /etc/apt/.sources.list.orig ]; then mv /etc/apt/.sources.list.orig /etc/apt/sources.list; fi; \
        rm -f /etc/apt/apt.conf.d/99doxtr-local-apt; \
        apt-get update; \
      fi; \
    else \
      apt-get update; \
    fi; \
    apt-get install -y --no-install-recommends \
      python3-full python3-venv python3-dev build-essential gcc g++ libffi-dev \
      wget curl aria2 unzip git ca-certificates; \
    if [ -f /etc/apt/sources.list.d/.ubuntu.sources.orig ]; then mv /etc/apt/sources.list.d/.ubuntu.sources.orig /etc/apt/sources.list.d/ubuntu.sources; fi; \
    if [ -f /etc/apt/.sources.list.orig ]; then mv /etc/apt/.sources.list.orig /etc/apt/sources.list; fi; \
    rm -f /etc/apt/apt.conf.d/99doxtr-local-apt; \
    apt-get clean && rm -rf /var/lib/apt/lists/*

# 1. Build the Python virtual environment
RUN python3 -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

WORKDIR /staging

# 2. Download the latest PlantUML
RUN curl -L "https://github.com/plantuml/plantuml/releases/download/v${PLANTUML_VER}/plantuml-${PLANTUML_VER}.jar" -o plantuml.jar

# 3. Get latest Draw.io
RUN ARCH=$(dpkg --print-architecture) && \
    if [ "$ARCH" = "amd64" ]; then \
        URL="https://github.com/jgraph/drawio-desktop/releases/download/v${DRAWIO_VER}/drawio-amd64-${DRAWIO_VER}.deb"; \
    elif [ "$ARCH" = "arm64" ]; then \
        URL="https://github.com/jgraph/drawio-desktop/releases/download/v${DRAWIO_VER}/drawio-arm64-${DRAWIO_VER}.deb"; \
    else \
        echo "Unsupported architecture: $ARCH" && exit 1; \
    fi && \
    curl -L "$URL" -o drawio.deb

# 4. Install d2 binary, as this is used in e.g. the 'terrastruct.d2' vscode extension
RUN curl -fsSL https://d2lang.com/install.sh | sh -s --

# 5. Pre-download the pinned bge-m3 ONNX weights (~2.3 GB) for doxtr-rag.
#    Pinned commit -> reproducible model revision matching the 1024-dim parity
#    contract. Staged here (slow, rarely changes); copied into the reactor image.
ARG BGE_M3_SHA=5617a9f61b028005a4858fdac845db406aefb181
RUN mkdir -p /staging/models/bge-m3 && \
    for f in model.onnx model.onnx_data config.json tokenizer.json \
             tokenizer_config.json special_tokens_map.json \
             sentencepiece.bpe.model Constant_7_attr__value; do \
      aria2c --dir=/staging/models/bge-m3 --out="$f" \
             --allow-overwrite=true --auto-file-renaming=false \
             --max-connection-per-server=8 --split=8 --min-split-size=20M \
             "https://huggingface.co/BAAI/bge-m3/resolve/${BGE_M3_SHA}/onnx/$f"; \
    done

# 6. Hugo (EXTENDED edition — required for SCSS/Dart Sass themes like docsy).

RUN ARCH=$(dpkg --print-architecture) && \
    case "$ARCH" in \
      amd64) HUGO_ARCH=linux-amd64 ;; \
      arm64) HUGO_ARCH=linux-arm64 ;; \
      *) echo "Unsupported architecture: $ARCH" && exit 1 ;; \
    esac && \
    curl -L "https://github.com/gohugoio/hugo/releases/download/v${HUGO_VER}/hugo_extended_${HUGO_VER}_${HUGO_ARCH}.tar.gz" \
      -o /tmp/hugo.tar.gz && \
    tar -xzf /tmp/hugo.tar.gz -C /staging hugo && \
    rm -f /tmp/hugo.tar.gz && \
    /staging/hugo version   # fails the build if the binary is wrong arch/edition

# 7. Dart Sass (standalone) — required by Hugo extended for modern SCSS themes
#    that use `@use`/`@forward` (e.g. docsy). 
RUN ARCH=$(dpkg --print-architecture) && \
    case "$ARCH" in \
      amd64) SASS_ARCH=linux-x64 ;; \
      arm64) SASS_ARCH=linux-arm64 ;; \
      *) echo "Unsupported architecture: $ARCH" && exit 1 ;; \
    esac && \
    curl -L "https://github.com/sass/dart-sass/releases/download/${DARTSASS_VER}/dart-sass-${DARTSASS_VER}-${SASS_ARCH}.tar.gz" \
      -o /tmp/dart-sass.tar.gz && \
    tar -xzf /tmp/dart-sass.tar.gz -C /staging && \
    rm -f /tmp/dart-sass.tar.gz   # extracts to /staging/dart-sass/