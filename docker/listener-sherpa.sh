#!/bin/sh
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# listener-sherpa.sh <dir>: fetches the sherpa-onnx library the listener links, checked against a pinned sha256.
# The crate's own build would download it unchecked, so builds point SHERPA_ONNX_ARCHIVE_DIR at <dir>. Its version is Cargo.toml's.
set -eu

dir=$1
version=2.0.4
case "$(uname -m)" in
    x86_64) name=linux-x64-shared-lib; sum=aa6c181dc00285bb56ad0c9d7dcce77e536d44e265f96cb87da29cc8761ab242 ;;
    aarch64) name=linux-aarch64-shared-cpu-lib; sum=1d2aa0aa974438cca101bb7cbf54995bf305ac0f6992d058f2b3fe29b5c2008c ;;
    *) echo "no sherpa-onnx build for $(uname -m)" >&2; exit 1 ;;
esac
file="sherpa-onnx-v$version-$name.tar.bz2"
mkdir -p "$dir"
curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$dir/$file" "https://github.com/k2-fsa/sherpa-onnx/releases/download/v$version/$file"
echo "$sum  $dir/$file" | sha256sum -c -
