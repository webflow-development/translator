#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/Koe-Maui/obj/local"
mkdir -p "$out"
case "${1:-}" in
  ios-arm64) sdk=iphoneos; triple=arm64-apple-ios17.0; metal=ON ;;
  iossimulator-arm64) sdk=iphonesimulator; triple=arm64-apple-ios17.0-simulator; metal=OFF ;;
  *) echo 'Expected ios-arm64 or iossimulator-arm64' >&2; exit 2 ;;
esac
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
rev=541bf376229d6c5cb61e4eb59b3c7629755b8271
curl --fail --location --retry 3 "https://github.com/ggml-org/llama.cpp/archive/$rev.tar.gz" -o "$work/src.tar.gz"
tar -xzf "$work/src.tar.gz" -C "$work"
src="$work/llama.cpp-$rev"
sysroot=$(xcrun --sdk "$sdk" --show-sdk-path)
cmake -S "$src" -B "$work/build" -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sysroot" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=OFF \
  -DGGML_OPENMP=OFF -DGGML_NATIVE=OFF -DGGML_METAL="$metal" -DGGML_METAL_EMBED_LIBRARY="$metal" -DGGML_BLAS=OFF -DGGML_ACCELERATE=ON \
  -DGGML_CPU_ARM_ARCH=armv8-a -DGGML_CCACHE=OFF -DGGML_LLAMAFILE=OFF
cmake --build "$work/build" --target llama --parallel 4
xcrun --sdk "$sdk" clang++ -std=c++17 -O3 -fobjc-arc -target "$triple" -isysroot "$sysroot" \
  -I"$src/include" -I"$src/ggml/include" -c Koe-Maui/Native/Koe.mm -o "$work/Koe.o"
find "$work/build" -type f \( -name 'libllama.a' -o -name 'libggml*.a' \) > "$work/libs"
xcrun libtool -static -o "$out/libkoe-$1.a" "$work/Koe.o" -filelist "$work/libs"
cp "$src/LICENSE" "$out/llama-license.txt"
curl -fsSL --retry 3 https://gemma.ai/resources/terms/ -o "$out/gemma-terms.html"
cat > "$out/NOTICE.txt" <<'NOTICE'
Gemma is provided under and subject to the Gemma Terms of Use found at gemma.ai/resources/terms
This model file is a text-only Q4_K_M GGUF conversion of Google's TranslateGemma 4B instruction-tuned weights by Menterium.
NOTICE
model=translategemma-4b-it-Q4_K_M.gguf
hash=e7d9523174272fca61264b339f06d10c6115426267bb0f752b0124084e487b8e
verify() { echo "$hash  $1" | shasum -a 256 -c -; }
if ! test -f "$out/koe.gguf" || ! verify "$out/koe.gguf"; then
  curl -fL --retry 3 "https://huggingface.co/Menterium/translategemma-4b-it-GGUF/resolve/main/$model" -o "$work/model"
  verify "$work/model"
  mv "$work/model" "$out/koe.gguf"
fi
