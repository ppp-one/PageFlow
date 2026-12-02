#!/bin/bash
# Downloads the sherpa-onnx static libraries and C header that Read Aloud's
# local voice models need. See Vendor/sherpa-onnx/README.md.
#
# The build works without them (the Mac's own voices only). The app itself
# never uses the network; this script is the only download.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Vendor/sherpa-onnx"
VERSION="v1.13.8"
ARCHIVE="sherpa-onnx-$VERSION-osx-arm64-static-lib.tar.bz2"
ARCHIVE_SHA256="9091bf160dc7fdacedbc906b212badf53c2993f4e5277a0e03998e96c31d60da"
HEADER_SHA256="2a1b95084be8fd1deb3228fcad2fd3f7f0258b64582f7402281ec174c7b7f4ce"

if [ "$(uname -m)" != "arm64" ]; then
    echo "error: the pinned libraries are for Apple silicon (arm64)" >&2
    exit 1
fi

check() {   # check <file> <sha256>
    local actual
    actual="$(shasum -a 256 "$1" | cut -d' ' -f1)"
    if [ "$actual" != "$2" ]; then
        echo "error: $1 has SHA-256 $actual, expected $2" >&2
        exit 1
    fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "==> Downloading $ARCHIVE"
curl -L --fail --silent --show-error -o "$TMP/$ARCHIVE" \
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/$VERSION/$ARCHIVE"
check "$TMP/$ARCHIVE" "$ARCHIVE_SHA256"

echo "==> Downloading c-api.h"
curl -L --fail --silent --show-error -o "$TMP/c-api.h" \
    "https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/$VERSION/sherpa-onnx/c-api/c-api.h"
check "$TMP/c-api.h" "$HEADER_SHA256"

tar -xjf "$TMP/$ARCHIVE" -C "$TMP"
rm -rf "$DEST/lib"
mkdir -p "$DEST/lib" "$DEST/CSherpaOnnx/include"
# The libraries the text-to-speech path links. The others (microphone input,
# the C++ wrapper) are not used.
for name in sherpa-onnx-c-api sherpa-onnx-core sherpa-onnx-fst sherpa-onnx-fstfar \
            sherpa-onnx-kaldifst-core kaldi-decoder-core kaldi-native-fbank-core \
            kissfft-float piper_phonemize espeak-ng ucd ssentencepiece_core onnxruntime; do
    cp "$TMP/${ARCHIVE%.tar.bz2}/lib/lib$name.a" "$DEST/lib/"
done
cp "$TMP/c-api.h" "$DEST/CSherpaOnnx/include/c-api.h"
echo "Installed sherpa-onnx $VERSION in $DEST"
