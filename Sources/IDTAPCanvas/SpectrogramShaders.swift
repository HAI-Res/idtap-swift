// The spectrogram shader, as source compiled at load time.
//
// Why a string and not a .metal file: adding Metal sources means editing Package.swift's
// resource rules, and Package.swift is a shared interface file owned by the integrator (see
// PLAN.md "Packages and ownership"). `makeLibrary(source:)` costs ~30 ms once per process and
// keeps this package self-contained. If the build later grows a metallib, only
// `SpectrogramRenderer.makeLibrary` changes.

let spectrogramShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float2 position;   // clip space, -1…1
    float2 uv;         // texture space, 0…1 (v = 0 is the FIRST matrix row = highest frequency)
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

struct Shading {
    float invMax;      // 1 / maxValue: raw byte -> 0…1 against the matrix maximum
    float power;       // the worker's intensity exponent
};

vertex VertexOut spectrogram_vertex(uint vid [[vertex_id]],
                                    const device VertexIn *verts [[buffer(0)]]) {
    VertexOut out;
    out.position = float4(verts[vid].position, 0.0, 1.0);
    out.uv = verts[vid].uv;
    return out;
}

fragment float4 spectrogram_fragment(VertexOut in [[stage_in]],
                                     texture2d<float> matrix [[texture(0)]],
                                     texture2d<float> colormap [[texture(1)]],
                                     constant Shading &shading [[buffer(0)]]) {
    constexpr sampler dataSampler(coord::normalized, address::clamp_to_edge,
                                  filter::linear, mip_filter::none);
    constexpr sampler lutSampler(coord::normalized, address::clamp_to_edge,
                                 filter::nearest, mip_filter::none);
    float raw = matrix.sample(dataSampler, in.uv).r;              // 0…1 == byte / 255
    float norm = clamp(raw * 255.0 * shading.invMax, 0.0, 1.0);
    float intensity = clamp(pow(norm, shading.power), 0.0, 1.0);
    // Match Colormap.rgba(at:) exactly: nearest of 256 entries by rounding, not by flooring
    // the 0…1 coordinate.
    float idx = round(intensity * 255.0);
    float2 lutCoord = float2((idx + 0.5) / 256.0, 0.5);
    return colormap.sample(lutSampler, lutCoord);
}
"""
