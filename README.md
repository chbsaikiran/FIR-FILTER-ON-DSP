# FIR Filter offload to Snapdragon DSP (Hexagon FastRPC)

This repo started as a **single C file** (`fir_filter_wo_circular_bufffer.c`) that runs a streaming FIR filter on the CPU.

We extended it so that:

- The **CPU (Android ARM64)** still does **file I/O** and **float ↔ fixed-point conversion**
- The **DSP (Hexagon on Snapdragon)** runs the **FIR core** (MAC loop + delay-line state) via **FastRPC**

Everything needed for the DSP-offload flow is under `android_fir_dsp/`.

---

## 1) What the original single C file did

File: `fir_filter_wo_circular_bufffer.c`

High-level flow:

1. Read `FILT_SIZE` floating-point coefficients from a binary file.
2. Read input floats in frames of `FRAME_SIZE`.
3. (With `USE_FIXED_PT_CODE` enabled) convert coefficients and input floats to fixed-point.
4. Run a streaming FIR:
   - Keep a delay line containing the last `(num_taps - 1)` samples.
   - Copy the new frame into the delay line.
   - For each output sample, perform a multiply-accumulate over all taps.
   - Shift the delay line to keep history for the next frame.
5. Convert output back to float and write to disk.

The important part for DSP-offload is the FIR core:

- **State**: delay line (history) must persist between calls/frames
- **Compute**: MAC loop over taps for each output sample

---

## 2) What we changed (CPU/DSP split)

We did **not** try to “run the whole program on the DSP”.

Instead we split responsibilities:

### CPU (Android / HLOS)

- Reads `filter_coeffs.bin` and `test_signal.bin`
- Converts floats to fixed (Q15) for DSP input
- Allocates physically-shareable buffers using `rpcmem_alloc`
- Opens a FastRPC session to the DSP and calls into DSP code:
  - `initCoeffs(coeffs_q15)`
  - `processFrame(in_q15) -> out_q15`
- Converts the DSP output back to float and writes `out_fir_dsp.bin`

### DSP (Hexagon)

- Stores coefficients and delay-line state in static memory (persistent across frames)
- Runs the FIR MAC loop for each frame
- Returns filtered output for the frame

This matches real-world Snapdragon offload patterns: CPU owns I/O and orchestration; DSP owns compute-heavy kernels.

---

## 3) Folder structure and meaning of each file

### Project root

- `fir_filter_wo_circular_bufffer.c`
  - Original standalone CPU implementation (reference).
- `android_fir_dsp/`
  - The DSP-offload implementation + build + deploy scripts.

### `android_fir_dsp/idl/`

- `idl/fir_dsp.idl`
  - **FastRPC IDL** (Interface Definition Language).
  - This is the single source of truth for the RPC API between CPU and DSP.
  - We define:
    - `initCoeffs(sequence<int16> coeffs, int32 num_taps)`
    - `processFrame(sequence<int16> in_frame, rout sequence<int16> out_frame, int32 frame_len, int32 inter_precision_bits)`

From this IDL, the QAIC compiler generates:

- `fir_dsp_stub.c` (CPU-side marshaling code)
- `fir_dsp_skel.c` (DSP-side unmarshaling + dispatch code)
- `fir_dsp.h` (header with prototypes and a default URI)

### `android_fir_dsp/dsp/`

- `dsp/fir_dsp_imp.c`
  - **DSP implementation** of the IDL methods.
  - Holds persistent state:
    - `s_coeffs[]` (taps)
    - `s_delay[]` (delay line)
  - Implements the same streaming FIR idea as the original C file:
    - copy new frame into delay line
    - for each output sample: MAC across taps
    - re-quantize using the same “rounded shift” formula:
      - `out = (((acc >> (inter_precision_bits - 1)) + 1) >> 1)`
    - shift delay line for next frame

### `android_fir_dsp/host/`

- `host/fir_filter_device.c`
  - **CPU executable** that runs on the Android board.
  - Responsibilities:
    - file I/O (coeffs/input/output)
    - float↔Q15 conversion
    - `rpcmem` buffers
    - FastRPC open + calls
  - Important environment variable:
    - `FIR_DSP_URI`
      - Overrides the default QAIC `fir_dsp_URI` so we can choose the right DSP domain at runtime.
      - Example: `file:///libfir_dsp_skel.so?fir_dsp_skel_handle_invoke&_modver=1.0&_dom=adsp`

- `host/fir_host_math.c`, `host/fir_host_math.h`
  - Host-side conversion helpers (float to Q15 and Q15 to float).

### `android_fir_dsp/include/`

- `include/fir_host_config.h`
  - Constants to keep host and DSP aligned with the original single-file settings:
    - `FIR_FRAME_SIZE`, `FIR_FILT_SIZE`
    - Q-format scale factors used during conversion

### Build + deploy scripts

- `android_fir_dsp/CMakeLists.txt`
  - Uses the Hexagon SDK CMake helpers (`hexagon_fun.cmake`) to build:
    - **Android (HLOS)** targets (arm64):
      - `ship/fir_filter_device` (executable)
      - `ship/libfir_dsp.so` (FastRPC stub library)
      - `ship/libc++_shared.so` (staged from NDK for deployment convenience)
    - **Hexagon (QURT)** target:
      - `ship/libfir_dsp_skel.so` (DSP module / skel)

- `android_fir_dsp/CMakePresets.json`
  - Small wrapper that includes the Hexagon SDK preset file via `PRESET_FILE`.

- `android_fir_dsp/build_fir_dsp.sh`
  - Builds both sides:
    - Hexagon skel (`--preset hexagon`)
    - Android host+stub (`--preset android`)
  - Uses the NDK that ships with the Hexagon SDK: `tools/android-ndk-r25c`

- `android_fir_dsp/run_fir_dsp_adb.sh`
  - Pushes required artifacts to the board, runs the host, and pulls output back.
  - Also handles two common beginner issues:
    - missing `libc++_shared.so` on device (pushes it)
    - wrong DSP domain path (chooses `cdsp` if present, otherwise `adsp`)

---

## 4) How the CPU calls the DSP (FastRPC basics)

FastRPC uses a **stub/skel** model:

- **Stub (CPU)**: packs arguments into an RPC message, sends it to the DSP
- **Skel (DSP)**: unpacks arguments, calls your implementation (`fir_dsp_imp.c`)

Steps at runtime:

1. CPU calls `fir_dsp_open(uri, &handle)`
2. FastRPC driver creates a process domain on the DSP and loads the skel module
3. CPU calls methods like `fir_dsp_processFrame(handle, ...)`
4. DSP runs the code and returns results to CPU

The **URI** tells FastRPC:

- **which `.so`** to load on the DSP (ex: `libfir_dsp_skel.so`)
- **which skel invoke symbol** to call (generated by QAIC)
- **which domain** to run in (`&_dom=adsp` or `&_dom=cdsp`)

---

## 5) Prerequisites (developer machine)

On this setup we used:

- Linux host
- Hexagon SDK installed at:
  - `/home/saikiran/Qualcomm/Hexagon_SDK/6.5.0.0`
- Android NDK (bundled with Hexagon SDK):
  - `$HEXAGON_SDK_ROOT/tools/android-ndk-r25c`
- `adb`
- `ninja`
- `cmake`

---

## 6) Build (DSP + CPU)

### One command (recommended)

```bash
export HEXAGON_SDK_ROOT=/home/saikiran/Qualcomm/Hexagon_SDK/6.5.0.0
cd android_fir_dsp
./build_fir_dsp.sh
```

Outputs:

- Hexagon DSP module:
  - `android_fir_dsp/hexagon_ReleaseG_toolv19_<DSP_ARCH>/ship/libfir_dsp_skel.so`
- Android host+stub:
  - `android_fir_dsp/android_ReleaseG_aarch64/ship/fir_filter_device`
  - `android_fir_dsp/android_ReleaseG_aarch64/ship/libfir_dsp.so`
  - `android_fir_dsp/android_ReleaseG_aarch64/ship/libc++_shared.so`

### DSP architecture note

`DSP_ARCH` must match your target family (examples: `v65`, `v68`, `v73`, etc.).

Set it like:

```bash
export DSP_ARCH=v68
./build_fir_dsp.sh
```

---

## 7) Run on the board (CPU drives, DSP computes)

The run script does everything:

```bash
cd android_fir_dsp
./run_fir_dsp_adb.sh
```

What it does:

1. Push host files to:
   - `/data/local/tmp/fir_dsp/`
     - `fir_filter_device`
     - `libfir_dsp.so`
     - `libc++_shared.so`
     - `filter_coeffs.bin`
     - `test_signal.bin`
2. Push DSP module (`libfir_dsp_skel.so`) into rfsa:
   - If `/vendor/lib/rfsa/cdsp` exists, use that domain
   - Else if `/vendor/lib/rfsa/adsp` exists (common on SDM710 Android 8.1), use that
3. Run:
   - sets `LD_LIBRARY_PATH` to include `/data/local/tmp/fir_dsp`
   - sets `FIR_DSP_URI` to select correct domain (`adsp` or `cdsp`)
   - executes `./fir_filter_device coeffs input output`
4. Pull output back to your machine:
   - `android_fir_dsp/out_fir_dsp_from_device.bin`

### Input/Output files

The script defaults to:

- local input:
  - `android_fir_dsp/filter_coeffs.bin`
  - `android_fir_dsp/test_signal.bin`
- device output:
  - `/data/local/tmp/fir_dsp/out_fir_dsp.bin`
- pulled output:
  - `android_fir_dsp/out_fir_dsp_from_device.bin`

You can override:

```bash
./run_fir_dsp_adb.sh /path/to/filter_coeffs.bin /path/to/test_signal.bin /path/to/save_output.bin
```

---

## 8) Common problems and fixes

### A) `CANNOT LINK EXECUTABLE ... libc++_shared.so not found`

Fix: `run_fir_dsp_adb.sh` now pushes `libc++_shared.so` from `android_.../ship/` to the device and sets `LD_LIBRARY_PATH`.

### B) `fir_dsp_open failed 57`

Meaning: FastRPC could not load the DSP module.

Common reasons:

- The skel `.so` is not in the right DSP module path for your BSP
- You selected the wrong domain (`cdsp` vs `adsp`)

Fix in this repo:

- `run_fir_dsp_adb.sh` auto-detects rfsa domain dirs
- `fir_filter_device` accepts `FIR_DSP_URI` so we can force the domain

If your device uses a different path, override:

```bash
REMOTE_SKEL_DIR=/your/dsp/module/path REMOTE_DOMAIN=adsp ./run_fir_dsp_adb.sh
```

### C) Permission issues pushing to `/vendor/lib/rfsa/...`

Some builds require:

- `adb root`
- `adb remount`

If your image is production-locked, you must package the skel using your BSP’s standard mechanism instead of pushing it.

---

## 9) “How did we get from one C file to these files?”

Step-by-step summary:

1. Identify the part to offload:
   - `fir_filter_fxd_pt()` is the compute kernel + state (delay line)
2. Define an RPC boundary:
   - IDL methods:
     - `initCoeffs()` (load coefficients, reset delay line)
     - `processFrame()` (filter one frame)
3. Implement DSP side:
   - `dsp/fir_dsp_imp.c` stores coefficients + delay line and runs MAC loop
4. Implement CPU side:
   - `host/fir_filter_device.c` keeps the original file-based workflow but replaces the CPU FIR call with FastRPC calls
5. Build both outputs:
   - `CMakeLists.txt` builds Android stub+host and Hexagon skel from the same IDL
6. Deploy and run:
   - `run_fir_dsp_adb.sh` pushes files, sets `FIR_DSP_URI`, runs, pulls output

---

## 10) Next improvements (optional)

If you continue this work, typical next steps are:

- Add HVX-optimized FIR (vectorized) on DSP for speed
- Use larger frames / batching to reduce RPC overhead
- Add a `setClocks()` RPC method to vote DSP clocks (HAP power APIs) if needed
- Add verification: compare DSP output vs CPU reference and compute RMSE

