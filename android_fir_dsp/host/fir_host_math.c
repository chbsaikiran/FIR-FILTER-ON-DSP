#include "fir_host_math.h"
#include <math.h>
#include <stdint.h>

static int32_t round_and_clip_f32(float value, int64_t min_val, int64_t max_val)
{
    int64_t rounded = (int64_t)roundf(value);
    if (rounded > max_val)
        return (int32_t)max_val;
    if (rounded < min_val)
        return (int32_t)min_val;
    return (int32_t)rounded;
}

static int16_t round_and_clip_f32_16(float value, int64_t min_val, int64_t max_val)
{
    int64_t rounded = (int64_t)roundf(value);
    if (rounded > max_val)
        return (int16_t)max_val;
    if (rounded < min_val)
        return (int16_t)min_val;
    return (int16_t)rounded;
}

int32_t fir_float_to_q31(float x, int32_t qfactor)
{
    float scaled = x * powf(2.0f, (float)qfactor);
    return round_and_clip_f32(scaled, -2147483648LL, 2147483647LL);
}

int16_t fir_float_to_q15(float x, int32_t qfactor)
{
    float scaled = x * powf(2.0f, (float)qfactor);
    return round_and_clip_f32_16(scaled, -32768LL, 32767LL);
}

float fir_q31_to_float(int32_t x, int32_t qfactor)
{
    return (float)x / powf(2.0f, (float)qfactor);
}

float fir_q15_to_float(int16_t x, int32_t qfactor)
{
    return (float)x / powf(2.0f, (float)qfactor);
}
