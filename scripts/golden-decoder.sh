#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
cache="${GOLDEN_DECODER_CACHE:-.build/golden-zstd-1.5.7}"
mkdir -p "$cache"
if [ ! -x "$cache/dictator-unzstd" ]; then
    stage=$(mktemp -d "$cache/src.XXXXXX")
    trap 'rm -rf "$stage"' EXIT
    curl -q -fsSL --retry 3 --max-time 120 https://codeload.github.com/facebook/zstd/tar.gz/refs/tags/v1.5.7 -o "$stage/source.tar.gz"
    digest=$(shasum -a 256 "$stage/source.tar.gz" | cut -d' ' -f1)
    [ "$digest" = 37d7284556b20954e56e1ca85b80226768902e2edabd3b649e9e72c0c9012ee3 ]
    tar -xzf "$stage/source.tar.gz" -C "$stage"
    MACOSX_DEPLOYMENT_TARGET=14.0 make -C "$stage/zstd-1.5.7/programs" HAVE_ZLIB=0 HAVE_LZMA=0 HAVE_LZ4=0 zstd-decompress >&2
    cp "$stage/zstd-1.5.7/LICENSE" "$cache/LICENSE"
    mv "$stage/zstd-1.5.7/programs/zstd-decompress" "$cache/dictator-unzstd"
fi
