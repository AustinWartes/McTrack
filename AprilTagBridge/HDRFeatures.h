#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct { float ax,ay,bx,by; } MCHDRMatch;
void *mc_hdr_features(const uint8_t *rgba,int32_t w,int32_t h);
void mc_hdr_free(void *features);
int32_t mc_hdr_matches(void *a,void *b,MCHDRMatch *out,int32_t capacity);
int32_t mc_hdr_remap(const uint8_t *rgba,int32_t w,int32_t h,const float *depth,int32_t dw,int32_t dh,const float *transform,const float *intrinsics,const float *targetIntrinsics,uint8_t *out,uint8_t *valid);
#ifdef __cplusplus
}
#endif
