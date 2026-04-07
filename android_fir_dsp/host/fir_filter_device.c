/**
 * Android HLOS executable: file I/O and float<->Q15 on CPU; FIR MAC + state on Hexagon via FastRPC.
 */

#include "fir_dsp.h"
#include "fir_host_config.h"
#include "fir_host_math.h"
#include "dsp_capabilities_utils.h"
#include "domain.h"

#include <AEEStdErr.h>
#include <remote.h>
#include <rpcmem.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if !defined(_WIN32)
#pragma weak remote_session_control
#endif

static int enable_unsigned_cdsp(void)
{
    if (!remote_session_control)
        return 0;
    struct remote_rpc_control_unsigned_module data;
    memset(&data, 0, sizeof(data));
    data.domain = CDSP_DOMAIN_ID;
    data.enable = 1;
    return remote_session_control(DSPRPC_CONTROL_UNSIGNED_MODULE, (void *)&data, sizeof(data));
}

int main(int argc, char *argv[])
{
    const char *path_coeffs = (argc > 1) ? argv[1] : "/data/local/tmp/filter_coeffs.bin";
    const char *path_input = (argc > 2) ? argv[2] : "/data/local/tmp/test_signal.bin";
    const char *path_output = (argc > 3) ? argv[3] : "/data/local/tmp/out_fir_dsp.bin";
    const char *uri_override = getenv("FIR_DSP_URI");
    const char *uri = (uri_override && uri_override[0]) ? uri_override : fir_dsp_URI;

    FILE *fcoeffs = NULL;
    FILE *finput = NULL;
    FILE *fout = NULL;
    float coeffs_f[FIR_FILT_SIZE];
    float in_f[FIR_FRAME_SIZE];
    int16_t *coeffs_q = NULL;
    int16_t *in_q = NULL;
    int16_t *out_q = NULL;
    remote_handle64 handle = (remote_handle64)-1;
    int ret;
    AEEResult ares;

    fcoeffs = fopen(path_coeffs, "rb");
    finput = fopen(path_input, "rb");
    fout = fopen(path_output, "wb");
    if (!fcoeffs || !finput || !fout) {
        fprintf(stderr, "Open failed (coeffs/in/out). Tried:\n  %s\n  %s\n  %s\n",
                path_coeffs, path_input, path_output);
        ret = 1;
        goto cleanup;
    }

    if (enable_unsigned_cdsp() != 0) {
        fprintf(stderr, "warning: remote_session_control unsigned PD failed (0x%x); open may still work on some builds\n",
                AEE_EFAILED);
    }

    ret = fir_dsp_open(uri, &handle);
    if (ret != 0 || handle == (remote_handle64)-1) {
        fprintf(stderr, "fir_dsp_open failed %d (uri=%s)\n", ret, uri);
        ret = 2;
        goto cleanup;
    }

    if (fread(coeffs_f, sizeof(float), (size_t)FIR_FILT_SIZE, fcoeffs) != (size_t)FIR_FILT_SIZE) {
        fprintf(stderr, "coeffs read failed\n");
        ret = 3;
        goto cleanup;
    }

    coeffs_q = (int16_t *)rpcmem_alloc(RPCMEM_HEAP_ID_SYSTEM, RPCMEM_DEFAULT_FLAGS,
                                         (size_t)FIR_FILT_SIZE * sizeof(int16_t));
    in_q = (int16_t *)rpcmem_alloc(RPCMEM_HEAP_ID_SYSTEM, RPCMEM_DEFAULT_FLAGS,
                                    (size_t)FIR_FRAME_SIZE * sizeof(int16_t));
    out_q = (int16_t *)rpcmem_alloc(RPCMEM_HEAP_ID_SYSTEM, RPCMEM_DEFAULT_FLAGS,
                                     (size_t)FIR_FRAME_SIZE * sizeof(int16_t));
    if (!coeffs_q || !in_q || !out_q) {
        fprintf(stderr, "rpcmem_alloc failed\n");
        ret = 4;
        goto cleanup;
    }

    for (int i = 0; i < FIR_FILT_SIZE; i++)
        coeffs_q[i] = fir_float_to_q15(coeffs_f[i], FIR_COEFF_Q_FACTOR);

    ares = fir_dsp_initCoeffs(handle, coeffs_q, FIR_FILT_SIZE, FIR_FILT_SIZE);
    if (ares != AEE_SUCCESS) {
        fprintf(stderr, "initCoeffs failed 0x%x\n", ares);
        ret = 5;
        goto cleanup;
    }

    for (;;) {
        size_t nr = fread(in_f, sizeof(float), (size_t)FIR_FRAME_SIZE, finput);
        if (nr < (size_t)FIR_FRAME_SIZE)
            break;

        for (int i = 0; i < FIR_FRAME_SIZE; i++)
            in_q[i] = fir_float_to_q15(in_f[i], FIR_INPT_Q_FACTOR);

        ares = fir_dsp_processFrame(handle, in_q, FIR_FRAME_SIZE, out_q, FIR_FRAME_SIZE,
                                    FIR_FRAME_SIZE, FIR_INTER_PRECISION_BITS);
        if (ares != AEE_SUCCESS) {
            fprintf(stderr, "processFrame failed 0x%x\n", ares);
            ret = 6;
            goto cleanup;
        }

        for (int i = 0; i < FIR_FRAME_SIZE; i++)
            in_f[i] = fir_q15_to_float(out_q[i], FIR_OUT_Q_FACTOR);

        if (fwrite(in_f, sizeof(float), (size_t)FIR_FRAME_SIZE, fout) != (size_t)FIR_FRAME_SIZE) {
            fprintf(stderr, "output write failed\n");
            ret = 7;
            goto cleanup;
        }
    }

    ret = 0;

cleanup:
    if (handle != (remote_handle64)-1)
        fir_dsp_close(handle);
    if (coeffs_q)
        rpcmem_free(coeffs_q);
    if (in_q)
        rpcmem_free(in_q);
    if (out_q)
        rpcmem_free(out_q);
    if (fcoeffs)
        fclose(fcoeffs);
    if (finput)
        fclose(finput);
    if (fout)
        fclose(fout);
    return ret;
}
