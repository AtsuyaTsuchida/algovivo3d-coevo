#pragma once
#include <simd/simd.h>

// Shared between Swift (bridging header) and the Metal shaders.
typedef struct {
    matrix_float4x4 viewProj;
    vector_float4 color;
    vector_float3 eye;
    vector_float3 lightDir;
    vector_float3 background;
    float extent;
    float alpha;
} Uniforms;
