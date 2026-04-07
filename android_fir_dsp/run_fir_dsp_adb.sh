#!/usr/bin/env bash
# Push FIR FastRPC artifacts to an Android Snapdragon board, run, and pull output.
set -euo pipefail

ADB_BIN="${ADB_BIN:-adb}"
ADB_SERIAL="${ANDROID_SERIAL:-${ADB_SERIAL:-}}"

ROOT="$(cd "$(dirname "$0")" && pwd)"

# Build output dirs (match build_fir_dsp.sh defaults)
BUILD="${BUILD:-ReleaseG}"
tools_version="${tools_version:-19}"
DSP_ARCH="${DSP_ARCH:-v68}"

HEX_DIR="${BUILD_DIR_HEX:-$ROOT/hexagon_${BUILD}_toolv${tools_version}_${DSP_ARCH}}"
AND_DIR="${BUILD_DIR_ANDROID:-$ROOT/android_${BUILD}_aarch64}"

HOST_BIN="${HOST_BIN:-$AND_DIR/ship/fir_filter_device}"
HOST_STUB_SO="${HOST_STUB_SO:-$AND_DIR/ship/libfir_dsp.so}"
DSP_SKEL_SO="${DSP_SKEL_SO:-$HEX_DIR/ship/libfir_dsp_skel.so}"

LOCAL_LIBCXX="${LOCAL_LIBCXX:-}"

LOCAL_COEFFS="${1:-$ROOT/filter_coeffs.bin}"
LOCAL_INPUT="${2:-$ROOT/test_signal.bin}"
LOCAL_OUTPUT="${3:-$ROOT/out_fir_dsp_from_device.bin}"

REMOTE_DIR="${REMOTE_DIR:-/data/local/tmp/fir_dsp}"
REMOTE_COEFFS="$REMOTE_DIR/filter_coeffs.bin"
REMOTE_INPUT="$REMOTE_DIR/test_signal.bin"
REMOTE_OUTPUT="$REMOTE_DIR/out_fir_dsp.bin"
REMOTE_LIBCXX="$REMOTE_DIR/libc++_shared.so"

REMOTE_RFSA_BASE="${REMOTE_RFSA_BASE:-/vendor/lib/rfsa}"
REMOTE_DOMAIN="${REMOTE_DOMAIN:-}"
REMOTE_SKEL_DIR="${REMOTE_SKEL_DIR:-}"
REMOTE_SKEL_NAME="${REMOTE_SKEL_NAME:-libfir_dsp_skel.so}"

adb_cmd() {
  if [[ -n "$ADB_SERIAL" ]]; then
    "$ADB_BIN" -s "$ADB_SERIAL" "$@"
  else
    "$ADB_BIN" "$@"
  fi
}

die() {
  echo "error: $*" >&2
  exit 1
}

[[ -f "$HOST_BIN" ]] || die "missing host binary: $HOST_BIN (build first)"
[[ -f "$HOST_STUB_SO" ]] || die "missing host stub: $HOST_STUB_SO (build first)"
[[ -f "$DSP_SKEL_SO" ]] || die "missing DSP skel: $DSP_SKEL_SO (build first)"
[[ -f "$LOCAL_COEFFS" ]] || die "missing coeffs file: $LOCAL_COEFFS"
[[ -f "$LOCAL_INPUT" ]] || die "missing input file: $LOCAL_INPUT"

if [[ -z "$LOCAL_LIBCXX" ]]; then
  # Prefer any libc++_shared.so that the build may have staged next to ship/
  if [[ -f "$AND_DIR/ship/libc++_shared.so" ]]; then
    LOCAL_LIBCXX="$AND_DIR/ship/libc++_shared.so"
  elif [[ -n "${HEXAGON_SDK_ROOT:-}" ]] && [[ -f "$HEXAGON_SDK_ROOT/tools/android-ndk-r25c/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so" ]]; then
    LOCAL_LIBCXX="$HEXAGON_SDK_ROOT/tools/android-ndk-r25c/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so"
  fi
fi

[[ -n "$LOCAL_LIBCXX" && -f "$LOCAL_LIBCXX" ]] || die "missing libc++_shared.so. Set LOCAL_LIBCXX=... (or set HEXAGON_SDK_ROOT so the script can find the NDK copy)."

echo "=== Device check ==="
adb_cmd wait-for-device
adb_cmd shell 'getprop ro.product.model; getprop ro.board.platform; getprop ro.build.fingerprint' || true

echo "=== Push host + inputs to $REMOTE_DIR ==="
adb_cmd shell "mkdir -p '$REMOTE_DIR'"
adb_cmd push "$HOST_BIN" "$REMOTE_DIR/"
adb_cmd push "$HOST_STUB_SO" "$REMOTE_DIR/"
adb_cmd push "$LOCAL_LIBCXX" "$REMOTE_LIBCXX"
adb_cmd push "$LOCAL_COEFFS" "$REMOTE_COEFFS"
adb_cmd push "$LOCAL_INPUT" "$REMOTE_INPUT"
adb_cmd shell "chmod 0755 '$REMOTE_DIR/fir_filter_device'"

echo "=== Install skel into rfsa (domain-select) ==="
if [[ -z "$REMOTE_SKEL_DIR" ]]; then
  # Pick a domain based on what exists on the device.
  # SDM710 / Android 8.1 images often expose only adsp under /vendor/lib/rfsa.
  if adb_cmd shell "ls -ld '$REMOTE_RFSA_BASE/cdsp' >/dev/null 2>&1"; then
    REMOTE_DOMAIN="${REMOTE_DOMAIN:-cdsp}"
    REMOTE_SKEL_DIR="$REMOTE_RFSA_BASE/cdsp"
  elif adb_cmd shell "ls -ld '$REMOTE_RFSA_BASE/adsp' >/dev/null 2>&1"; then
    REMOTE_DOMAIN="${REMOTE_DOMAIN:-adsp}"
    REMOTE_SKEL_DIR="$REMOTE_RFSA_BASE/adsp"
  else
    echo "warning: no rfsa domain dirs found under '$REMOTE_RFSA_BASE' (expected e.g. adsp/cdsp)."
    echo "         Set REMOTE_SKEL_DIR to your BSP’s DSP module directory."
    REMOTE_DOMAIN="${REMOTE_DOMAIN:-adsp}"
    REMOTE_SKEL_DIR=""
  fi
fi

REMOTE_SKEL=""
if [[ -n "$REMOTE_SKEL_DIR" ]]; then
  REMOTE_SKEL="$REMOTE_SKEL_DIR/$REMOTE_SKEL_NAME"
  echo "skel target: $REMOTE_SKEL (domain=$REMOTE_DOMAIN)"
  set +e
  adb_cmd root >/dev/null 2>&1
  adb_cmd remount >/dev/null 2>&1
  set -e
  set +e
  adb_cmd push "$DSP_SKEL_SO" "$REMOTE_SKEL" >/dev/null 2>&1
  PUSH_OK=$?
  set -e
  if [[ $PUSH_OK -ne 0 ]]; then
    echo "warning: could not push skel to '$REMOTE_SKEL' (needs root/remount or a writable DSP module path)."
  else
    echo "skel installed: $REMOTE_SKEL"
  fi
else
  echo "warning: REMOTE_SKEL_DIR is empty; skipping skel push."
  PUSH_OK=1
fi

echo "=== Run ==="
# Put our dir first; also include typical vendor lib64 paths in case dsprpc libs are not in /system.
# Also provide FIR_DSP_URI so fir_filter_device can choose the correct DSP domain.
FIR_URI="file:///$REMOTE_SKEL_NAME?fir_dsp_skel_handle_invoke&_modver=1.0&_dom=${REMOTE_DOMAIN}"
RUN_CMD="cd '$REMOTE_DIR' && export LD_LIBRARY_PATH='$REMOTE_DIR:/vendor/lib64:/system/lib64' && export FIR_DSP_URI='$FIR_URI' && ./fir_filter_device '$REMOTE_COEFFS' '$REMOTE_INPUT' '$REMOTE_OUTPUT'"
adb_cmd shell "$RUN_CMD"

echo "=== Pull output ==="
adb_cmd pull "$REMOTE_OUTPUT" "$LOCAL_OUTPUT"
echo "wrote: $LOCAL_OUTPUT"

