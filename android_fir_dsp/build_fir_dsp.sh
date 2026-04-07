#!/usr/bin/env bash
# Build FastRPC FIR offload for Snapdragon (CDSP). Requires Hexagon SDK env.
set -euo pipefail

command -v ninja >/dev/null || {
  echo "ninja not found; install the ninja-build package (or set Ninja_path)."
  exit 1
}

: "${HEXAGON_SDK_ROOT:?Set HEXAGON_SDK_ROOT to your Hexagon SDK root}"
export PRESET_FILE="${PRESET_FILE:-$HEXAGON_SDK_ROOT/build/cmake/CMakePresetsHLOS.json}"
export ANDROID_ROOT_DIR="${ANDROID_ROOT_DIR:-$HEXAGON_SDK_ROOT/tools/android-ndk-r25c}"
if [[ -z "${CMAKE_ROOT_PATH:-}" ]]; then
  _cm="$(command -v cmake)"
  CMAKE_ROOT_PATH="$(dirname "$(dirname "$_cm")")"
fi
export CMAKE_ROOT_PATH
export Ninja_path="${Ninja_path:-$(command -v ninja)}"
export DEFAULT_HEXAGON_TOOLS_ROOT="${DEFAULT_HEXAGON_TOOLS_ROOT:-$HEXAGON_SDK_ROOT/tools/HEXAGON_Tools/19.0.07}"
export HEXAGON_TOOLS_PATH="${HEXAGON_TOOLS_PATH:-$DEFAULT_HEXAGON_TOOLS_ROOT}"
export CMAKE_BIN="${CMAKE_ROOT_PATH}/bin/cmake"

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

export BUILD="ReleaseG"
export CMAKE_BUILD_TYPE="${CMAKE_BUILD_TYPE:-Release}"
export tools_version="${tools_version:-19}"
export DSP_ARCH="${DSP_ARCH:-v65}"

HEX_DIR="${BUILD_DIR_HEX:-hexagon_${BUILD}_toolv${tools_version}_${DSP_ARCH}}"
AND_DIR="${BUILD_DIR_ANDROID:-android_${BUILD}_aarch64}"

echo "=== Configuring + building Hexagon skel -> $HEX_DIR ==="
export BUILD_DIR="$HEX_DIR"
"$CMAKE_BIN" --preset hexagon
"$CMAKE_BIN" --build --preset hexagon -j"$(nproc 2>/dev/null || echo 4)" --config Release

echo "=== Configuring + building Android HLOS -> $AND_DIR ==="
export BUILD_DIR="$AND_DIR"
"$CMAKE_BIN" --preset android
"$CMAKE_BIN" --build --preset android -j"$(nproc 2>/dev/null || echo 4)" --config Release

echo "Done."
echo "  Skel (push to device, e.g. /vendor/lib/rfsa/cdsp or as required by your BSP):"
echo "    $ROOT/$HEX_DIR/ship/libfir_dsp_skel.so"
echo "  Host:"
echo "    $ROOT/$AND_DIR/ship/fir_filter_device"
echo "    $ROOT/$AND_DIR/ship/libfir_dsp.so"
