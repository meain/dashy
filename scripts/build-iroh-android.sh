#!/usr/bin/env bash
# Cross-compile dashy-iroh for the phone (arm64) and put it where Gradle packs it as libdashy_iroh.so.
# Needs the Rust target (aarch64-linux-android, e.g. from the iroh/flake.nix shell) and an Android NDK
# (ANDROID_NDK_HOME, or the newest one under ~/Android/sdk-dashy/ndk).
set -euo pipefail
cd "$(dirname "$0")/../iroh"

sdk="${DASHY_ANDROID_SDK:-$HOME/Android/sdk-dashy}"
ndk="${ANDROID_NDK_HOME:-$(ls -d "$sdk"/ndk/* 2>/dev/null | sort -V | tail -1)}"
[ -d "$ndk" ] || { echo "No Android NDK found (set ANDROID_NDK_HOME)" >&2; exit 1; }
case "$(uname -s)" in Darwin) host=darwin-x86_64 ;; *) host=linux-x86_64 ;; esac
bin="$ndk/toolchains/llvm/prebuilt/$host/bin"
api=31
target=aarch64-linux-android

export CC_aarch64_linux_android="$bin/${target}${api}-clang"
export AR_aarch64_linux_android="$bin/llvm-ar"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$bin/${target}${api}-clang"

cargo build --release --target "$target"
out=../android/app/src/main/jniLibs/arm64-v8a
mkdir -p "$out"
cp "target/$target/release/dashy-iroh" "$out/libdashy_iroh.so"
ls -l "$out/libdashy_iroh.so"
