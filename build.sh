#!/usr/bin/env bash
# build.sh — build the patched eDBG binary from upstream source.
#
#   EDBG_SRC=<upstream checkout> ANDROID_NDK=<ndk> ./build.sh [output]
#
# EDBG_SRC must be ShinoLeah/eDBG with its submodules, plus the files that
# upstream's build_env.sh downloads into assets/ (bpftool and two BTF archives).
# It is copied, never modified. Paths and timestamps are kept out of the result,
# so the same source and toolchain give the same file: compare with SHA256SUMS.
# KEEP_MODULE=<file> also saves the compiled eBPF module for inspection.
# Built with the Go version in GO_VERSION, which any Go from 1.21 on downloads and
# verifies by itself, and NDK 27.2.12479018 (its clang also builds the eBPF part).
set -euo pipefail

GO_VERSION=go1.27.5
REV=00063c967dec79748c8fe9397290b9c481b06963   # upstream tag v2.3.0
SUBMODULES="ebpf:61cbc4a37e8264c3788494a74dcec992c636b918
ebpfmanager:f0f47969312f26ab62d9ef25a01ed0aafc128e67
libbpf:18f843023836351b511b94df88fa9ea3c2e815c4"
BTF1=rock5b-5.10-f9d1b1529-arm64.btf MIN1=rock5b-5.10-arm64_min.btf
BTF2=a12-5.10-arm64.btf MIN2=a12-5.10-arm64_min.btf

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="$(realpath -m "${1:-${REPO_DIR}/bin/eDBG_v2.3.0-local7}")"
: "${EDBG_SRC:?set EDBG_SRC to an eDBG checkout}"
: "${ANDROID_NDK:?set ANDROID_NDK to an NDK directory}"
CC="$(echo "${ANDROID_NDK}"/toolchains/llvm/prebuilt/*/bin/aarch64-linux-android29-clang)"
[ -x "${CC}" ] || { echo "[FAIL] no aarch64 Android clang under ${ANDROID_NDK}" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
SRC="${WORK}/src"

# Committed files only, so local edits in EDBG_SRC cannot leak into the build.
echo "[..] exporting ${REV}"
mkdir -p "${SRC}/assets"
git -C "${EDBG_SRC}" archive "${REV}" | tar -x -C "${SRC}"
while IFS=: read -r name rev; do
  mkdir -p "${SRC}/${name}"
  git -C "${EDBG_SRC}/${name}" archive "${rev}" | tar -x -C "${SRC}/${name}"
done <<<"${SUBMODULES}"
for f in bpftool "${BTF1}" "${BTF2}"; do cp "${EDBG_SRC}/assets/${f}" "${SRC}/assets/"; done
cd "${SRC}"
sha256sum --quiet -c - <<'SUMS'
f54f5a73e5d5edad8e15148271f10585b04ab5a54a4aa637bdc74ca465242971  assets/bpftool
16391a6bce3bee4dee222237349c8703e0a70632ba3d8468dc441ce37060e18a  assets/rock5b-5.10-f9d1b1529-arm64.btf
a18adaa1a66108462e936a666acbe1a7e3fc124e74109d59aabcfacdc5e5aac7  assets/a12-5.10-arm64.btf
SUMS

for p in "${REPO_DIR}"/patches/*.patch; do
  echo "[..] ${p##*/}"
  patch -s -p1 --fuzz=0 <"${p}"
done

echo "[..] eBPF module"
# Upstream's flags, minus the build path in the debug info.
"${CC%/*}/clang" -D__TARGET_ARCH_arm64 --target=bpf -c -nostdlibinc -no-canonical-prefixes -O2 -g \
  -ffile-prefix-map="${SRC}=." -fdebug-compilation-dir=. \
  -I libbpf/src -I ebpf_module -o assets/ebpf_module.o ebpf_module/ebpf_module.c
# The BTF must be generated from this exact module; a stale pair is what breaks
# upstream's v2.3.0 release build.
chmod +x assets/bpftool
assets/bpftool gen min_core_btf "assets/${BTF1}" "assets/${MIN1}" assets/ebpf_module.o
assets/bpftool gen min_core_btf "assets/${BTF2}" "assets/${MIN2}" assets/ebpf_module.o

echo "[..] eDBG"
# Settings inherited from the caller would change the result.
unset CGO_CFLAGS CGO_CPPFLAGS CGO_CXXFLAGS CGO_LDFLAGS GOARM64 GOEXPERIMENT GODEBUG
export GOFLAGS=-mod=mod GOTOOLCHAIN="${GO_VERSION}"
[ "$(go env GOVERSION)" = "${GO_VERSION}" ] || { echo "[FAIL] could not get ${GO_VERSION}" >&2; exit 1; }
go run github.com/shuLhan/go-bindata/cmd/go-bindata -pkg assets -modtime 1 -mode 420 \
  -o assets/ebpf_probe.go config/config_syscall_*.json assets/ebpf_module.o \
  "assets/${MIN1}" "assets/${MIN2}" preload_libs/*.so
export CC CXX="${CC}++" CGO_ENABLED=1 GOARCH=arm64 GOOS=android
go build -trimpath -buildvcs=false \
  -ldflags "-w -s -extldflags '-Wl,--hash-style=sysv'" -o "${OUT}" .
if [ -n "${KEEP_MODULE:-}" ]; then cp assets/ebpf_module.o "${KEEP_MODULE}"; fi
sha256sum "${OUT}"
