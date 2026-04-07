#include "fir_dsp.h"
#include "AEEStdErr.h"
#include <stdint.h>
#include <string.h>

#ifndef __QAIC_IMPL
#define __QAIC_IMPL(ff) ff
#endif

#define FIR_MAX_TAPS 64
#define FIR_MAX_FRAME 1024

static int16_t s_delay[(FIR_MAX_TAPS - 1) + FIR_MAX_FRAME];
static int16_t s_coeffs[FIR_MAX_TAPS];
static int32_t s_num_taps;

static inline int64_t mac_add(int64_t sum, int16_t x, int16_t y)
{
    return sum + (int64_t)x * (int64_t)y;
}

AEEResult __QAIC_IMPL(fir_dsp_open)(const char *uri, remote_handle64 *h)
{
    (void)uri;
    if (!h)
        return AEE_EBADPARM;
    *h = (remote_handle64)(uintptr_t)1;
    return AEE_SUCCESS;
}

AEEResult __QAIC_IMPL(fir_dsp_close)(remote_handle64 h)
{
    (void)h;
    return AEE_SUCCESS;
}

AEEResult __QAIC_IMPL(fir_dsp_initCoeffs)(remote_handle64 h, const int16 *coeffs, int coeffsLen, int32 num_taps)
{
    (void)h;
    if (!coeffs || num_taps < 1 || num_taps > FIR_MAX_TAPS || coeffsLen < num_taps)
        return AEE_EBADPARM;

    memcpy(s_coeffs, coeffs, (size_t)num_taps * sizeof(int16_t));
    s_num_taps = num_taps;
    memset(s_delay, 0, sizeof(s_delay));
    return AEE_SUCCESS;
}

AEEResult __QAIC_IMPL(fir_dsp_processFrame)(
    remote_handle64 h,
    const int16 *in_frame,
    int in_frameLen,
    int16 *out_frame,
    int out_frameLen,
    int32 frame_len,
    int32 inter_precision_bits)
{
    int32_t n, k;
    int64_t acc;
    const int16_t *coeffp;
    int16_t *inputp;

    (void)h;
    if (!in_frame || !out_frame || s_num_taps < 1)
        return AEE_EBADPARM;
    if (frame_len < 1 || frame_len > FIR_MAX_FRAME)
        return AEE_EBADPARM;
    if (in_frameLen < frame_len || out_frameLen < frame_len)
        return AEE_EBADPARM;
    if (inter_precision_bits < 1 || inter_precision_bits > 31)
        return AEE_EBADPARM;

    memcpy(&s_delay[s_num_taps - 1], in_frame, (size_t)frame_len * sizeof(int16_t));

    for (n = 0; n < frame_len; n++) {
        coeffp = s_coeffs;
        inputp = &s_delay[s_num_taps - 1 + n];
        acc = 0;
        for (k = 0; k < s_num_taps; k++)
            acc = mac_add(acc, *coeffp++, *inputp--);
        out_frame[n] = (int16_t)(((acc >> (inter_precision_bits - 1)) + 1) >> 1);
    }

    memmove(&s_delay[0], &s_delay[frame_len], (size_t)(s_num_taps - 1) * sizeof(int16_t));
    return AEE_SUCCESS;
}
