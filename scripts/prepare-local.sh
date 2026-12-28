#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/Koe-Maui/obj/local"
mkdir -p "$out"
case "${1:-}" in
  ios-arm64) sdk=iphoneos; triple=arm64-apple-ios17.0 ;;
  iossimulator-arm64) sdk=iphonesimulator; triple=arm64-apple-ios17.0-simulator ;;
  *) echo 'Expected ios-arm64 or iossimulator-arm64' >&2; exit 2 ;;
esac
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
rev=74d4f5b041ad837153b0e90fc864b8290e01d8d5
curl --fail --location --retry 3 "https://github.com/ggml-org/llama.cpp/archive/$rev.tar.gz" -o "$work/src.tar.gz"
tar -xzf "$work/src.tar.gz" -C "$work"
src="$work/llama.cpp-$rev"
sysroot=$(xcrun --sdk "$sdk" --show-sdk-path)
cmake -S "$src" -B "$work/build" -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sysroot" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=OFF \
  -DGGML_OPENMP=OFF -DGGML_NATIVE=OFF -DGGML_METAL=OFF -DGGML_BLAS=OFF -DGGML_ACCELERATE=ON \
  -DGGML_CPU_ARM_ARCH=armv8-a -DGGML_CCACHE=OFF -DGGML_LLAMAFILE=OFF
cmake --build "$work/build" --target llama --parallel 4
xcrun --sdk "$sdk" clang++ -std=c++17 -O3 -fobjc-arc -target "$triple" -isysroot "$sysroot" \
  -I"$src/include" -I"$src/ggml/include" -c Koe-Maui/Native/Koe.mm -o "$work/Koe.o"
find "$work/build" -type f \( -name 'libllama.a' -o -name 'libggml*.a' \) > "$work/libs"
xcrun libtool -static -o "$out/libkoe-$1.a" "$work/Koe.o" -filelist "$work/libs"
cp "$src/LICENSE" "$out/llama-license.txt"
curl -fsSL --retry 3 https://www.apache.org/licenses/LICENSE-2.0.txt -o "$out/qwen-license.txt"
model=qwen2.5-1.5b-instruct-q4_k_m.gguf
hash=6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e
verify() { echo "$hash  $1" | shasum -a 256 -c -; }
if ! test -f "$out/koe.gguf" || ! verify "$out/koe.gguf"; then
  curl -fL --retry 3 "https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/$model" -o "$work/model"
  verify "$work/model"
  mv "$work/model" "$out/koe.gguf"
fi
