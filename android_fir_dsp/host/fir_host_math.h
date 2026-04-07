#ifndef FIR_HOST_MATH_H
#define FIR_HOST_MATH_H

#include <stdint.h>

int32_t fir_float_to_q31(float x, int32_t qfactor);
int16_t fir_float_to_q15(float x, int32_t qfactor);
float fir_q31_to_float(int32_t x, int32_t qfactor);
float fir_q15_to_float(int16_t x, int32_t qfactor);

#endif
