//
//  Shaders.metal
//  FluidDynamicsMetal
//
//  Created by Andrei-Sergiu Pițiș on 02/08/2017.
//  Copyright © 2017 Andrei-Sergiu Pițiș. All rights reserved.
//

#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float2 position [[attribute(0)]];
    float2 textureCoorinates [[attribute(1)]];
};

struct VertexOut {
    float4 position [[position]];
    float2 textureCoorinates;
};

//Render to screen
vertex VertexOut vertexShader(constant VertexIn* vertexArray [[buffer(0)]], unsigned int vid [[vertex_id]]) {

    VertexIn vertexData = vertexArray[vid];
    VertexOut vertexDataOut;
    vertexDataOut.position = float4(vertexData.position.x, vertexData.position.y, 0.0, 1.0);
    vertexDataOut.textureCoorinates = vertexData.textureCoorinates.xy;
    return vertexDataOut;
}

fragment half4 visualizeScalar(VertexOut fragmentIn [[stage_in]], texture2d<float, access::sample> tex2d [[texture(0)]]) {
    constexpr sampler sampler2d(filter::nearest);

    half4 color = half4(tex2d.sample(sampler2d, fragmentIn.textureCoorinates));

    return half4(half3(0.0, 0.06, 0.19) * abs(color.xxx), 1.0);
}

fragment half4 visualizeVector(VertexOut fragmentIn [[stage_in]], texture2d<float, access::sample> tex2d [[texture(0)]]) {
    constexpr sampler sampler2d(filter::nearest);

    half4 color = half4(tex2d.sample(sampler2d, fragmentIn.textureCoorinates));

    return half4(half4(0.5) + 0.5 * color);
}

// Preserve both RG16F channels over the entire normalized field on resize.
fragment half2 resampleField(VertexOut fragmentIn [[stage_in]],
                             texture2d<float, access::sample> oldField [[texture(0)]],
                             constant float2 &velocityScale [[buffer(0)]]) {
    constexpr sampler clampedSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
    return half2(oldField.sample(clampedSampler, fragmentIn.textureCoorinates).xy * velocityScale);
}

//Fluid Dynamics Render Encoder

// GPU ABI: matches StaticData in SimulationTypes.swift. Offsets: 0, 80, 160, 168,
// 176, 184, 192; total size 208, alignment 16. See RendererContactTests.
struct BufferData {
    float2 positions[10];
    float2 impulses[10];

    float2 impulseScalar;
    float2 offsets;

    float2 screenSize;

    float inkRadius;
    float4 tuning;
};

inline float2 bilerpFrag(sampler textureSampler, texture2d<float> texture, float2 p, float2 screenSize) {
    float4 ij; // i0, j0, i1, j1
    ij.xy = floor(p - 0.5) + 0.5;
    ij.zw = ij.xy + 1.0;

    float4 uv = ij / screenSize.xyxy;
    float2 d11 = texture.sample(textureSampler, uv.xy).xy;
    float2 d21 = texture.sample(textureSampler, uv.zy).xy;
    float2 d12 = texture.sample(textureSampler, uv.xw).xy;
    float2 d22 = texture.sample(textureSampler, uv.zw).xy;

    float2 a = p - ij.xy;

    return mix(mix(d11, d21, a.x), mix(d12, d22, a.x), a.y);
}

inline half gaussSplat(half2 p, half r)
{
    return exp(-dot(p, p) / r);
}

fragment half2 applyForceVector(VertexOut fragmentIn [[stage_in]], texture2d<float, access::sample> input [[texture(0)]], constant BufferData &bufferData [[buffer(0)]]) {
    constexpr sampler fluid_sampler(filter::nearest);

    half2 screenSize = half2(bufferData.screenSize);
    float radius = bufferData.inkRadius;

    half2 color = half2(input.sample(fluid_sampler, fragmentIn.textureCoorinates).xy);
    half2 final = color;

    for (int i=0; i<10; ++i) {
        half2 impulse = half2(bufferData.impulses[i]);
        half2 location = half2(bufferData.positions[i]);

        if (location.x == location.y && location.x == 0) {
            continue;
        }

        half2 coords = location - half2(fragmentIn.textureCoorinates).xy * screenSize;
        half2 splat = impulse * gaussSplat(coords, radius);

        final = final + splat;
    }
    return final;
}

fragment half2 applyForceScalar(VertexOut fragmentIn [[stage_in]], texture2d<float, access::sample> input [[texture(0)]], constant BufferData &bufferData [[buffer(0)]]) {
    constexpr sampler fluid_sampler(filter::nearest);

    half2 impulseScalar = half2(bufferData.impulseScalar);
    half2 screenSize = half2(bufferData.screenSize);
    float radius = bufferData.inkRadius;

    half2 color = half2(input.sample(fluid_sampler, fragmentIn.textureCoorinates).xy);
    half2 final = color;

    for (int i=0; i<10; ++i) {
        half2 location = half2(bufferData.positions[i]);

        if (location.x == location.y && location.x == 0) {
            continue;
        }

        half2 coords = location - half2(fragmentIn.textureCoorinates).xy * screenSize;
        half2 splat = impulseScalar * gaussSplat(coords, radius);

        final = final + splat;
    }
    return final;
}

inline half2 advectField(float2 coordinates, texture2d<float> velocity, texture2d<float> advected,
                         constant BufferData &data, float retention) {
    constexpr sampler fluid_sampler(filter::nearest);
    float2 uv = coordinates * data.screenSize - velocity.sample(fluid_sampler, coordinates).xy;
    return half(retention) * half2(bilerpFrag(fluid_sampler, advected, uv, data.screenSize));
}
fragment half2 advect(VertexOut in [[stage_in]], texture2d<float> velocity [[texture(0)]],
                      texture2d<float> source [[texture(1)]], constant BufferData &data [[buffer(0)]]) {
    return advectField(in.textureCoorinates, velocity, source, data, data.tuning.x);
}
fragment half2 advectVelocity(VertexOut in [[stage_in]], texture2d<float> velocity [[texture(0)]],
                      texture2d<float> source [[texture(1)]], constant BufferData &data [[buffer(0)]]) {
    return advectField(in.textureCoorinates, velocity, source, data, data.tuning.z);
}

fragment half2 divergence(VertexOut fragmentIn [[stage_in]], texture2d<float, access::sample> velocity [[texture(0)]], constant BufferData &bufferData [[buffer(0)]]) {

    constexpr sampler fluid_sampler(filter::nearest);

    float2 uv = fragmentIn.textureCoorinates;

    float2 offsets = bufferData.offsets;

    float2 xOffset = float2(offsets.x, 0.0);
    float2 yOffset = float2(0.0, offsets.y);

    float vl = velocity.sample(fluid_sampler, uv - xOffset).x;
    float vr = velocity.sample(fluid_sampler, uv + xOffset).x;
    float vb = velocity.sample(fluid_sampler, uv - yOffset).y;
    float vt = velocity.sample(fluid_sampler, uv + yOffset).y;

    float scale = 0.5;
    float divergence = scale * (vr - vl + vt - vb);

    return half2(divergence, 0.0);
}

fragment half2 jacobi(VertexOut fragmentIn [[stage_in]], texture2d<half, access::sample> x [[texture(0)]], texture2d<half, access::sample> b [[texture(1)]], constant BufferData &bufferData [[buffer(0)]]) {

    constexpr sampler fluid_sampler(filter::nearest);

    float2 uv = fragmentIn.textureCoorinates;

    float2 offsets = bufferData.offsets;

    float2 xOffset = float2(offsets.x, 0.0);
    float2 yOffset = float2(0.0, offsets.y);

    half xl = x.sample(fluid_sampler, uv - xOffset).x;
    half xr = x.sample(fluid_sampler, uv + xOffset).x;
    half xb = x.sample(fluid_sampler, uv - yOffset).x;
    half xt = x.sample(fluid_sampler, uv + yOffset).x;

    half bc = b.sample(fluid_sampler, uv).x;

    half alpha = -1;
    half beta = 4;

    half result = (xl + xr + xb + xt + alpha * bc) / beta;

    return half2(result, 0.0);
}

fragment half2 vorticity(VertexOut fragmentIn [[stage_in]], texture2d<float, access::sample> velocity [[texture(0)]], constant BufferData &bufferData [[buffer(0)]]) {

    constexpr sampler fluid_sampler(filter::nearest);

    float2 uv = fragmentIn.textureCoorinates;

    float2 offsets = bufferData.offsets;

    float2 xOffset = float2(offsets.x, 0.0);
    float2 yOffset = float2(0.0, offsets.y);

    float vl = velocity.sample(fluid_sampler, uv - xOffset).y;
    float vr = velocity.sample(fluid_sampler, uv + xOffset).y;
    float vb = velocity.sample(fluid_sampler, uv - yOffset).x;
    float vt = velocity.sample(fluid_sampler, uv + yOffset).x;

    float scale = 0.5;

    return half2(scale * ((vr - vl) - (vt - vb)), 0.0);
}

fragment half2 vorticityConfinement(VertexOut fragmentIn [[stage_in]], texture2d<float, access::sample> velocity [[texture(0)]], texture2d<float, access::sample> vorticity [[texture(1)]], constant BufferData &bufferData [[buffer(0)]]) {

    constexpr sampler fluid_sampler(filter::nearest);

    float2 screenSize = bufferData.screenSize;

    float2 uv = fragmentIn.textureCoorinates;

    float2 offsets = bufferData.offsets;

    float2 xOffset = float2(offsets.x, 0.0);
    float2 yOffset = float2(0.0, offsets.y);

    float vl = vorticity.sample(fluid_sampler, uv - xOffset).x;
    float vr = vorticity.sample(fluid_sampler, uv + xOffset).x;
    float vb = vorticity.sample(fluid_sampler, uv - yOffset).x;
    float vt = vorticity.sample(fluid_sampler, uv + yOffset).x;
    float vc = vorticity.sample(fluid_sampler, uv).x;

    float scale = 0.5;

    float timestep = 1.0;
    float epsilon = 2.4414e-4;
    float2 curl = float2(bufferData.tuning.y);


    float2 force = scale * float2(abs(vt) - abs(vb), abs(vr) - abs(vl));
    float lengthSquared = max(epsilon, dot(force, force));
    force *= rsqrt(lengthSquared) * curl * vc;
    force.y *= -1.0;

    float2 velc = velocity.sample(fluid_sampler, uv).xy;
    float2 result = velc + (timestep * force);

    //Boundary
    float2 gridValue = uv * screenSize;
    if(gridValue.x <= 1 || gridValue.y <= 1 || gridValue.x >= screenSize.x - 1 || gridValue.y >= screenSize.y - 1) {
        result = float2(0.0);
    }

    return half2(result.x, result.y);
}

fragment half2 gradient(VertexOut fragmentIn [[stage_in]], texture2d<float, access::sample> p [[texture(0)]], texture2d<float, access::sample> w [[texture(1)]], constant BufferData &bufferData [[buffer(0)]]) {

    constexpr sampler fluid_sampler(filter::nearest);

    float2 screenSize = bufferData.screenSize;

    float2 uv = fragmentIn.textureCoorinates;

    float2 offsets = bufferData.offsets;

    float2 xOffset = float2(offsets.x, 0.0);
    float2 yOffset = float2(0.0, offsets.y);

    float pl = p.sample(fluid_sampler, uv - xOffset).x;
    float pr = p.sample(fluid_sampler, uv + xOffset).x;
    float pb = p.sample(fluid_sampler, uv - yOffset).x;
    float pt = p.sample(fluid_sampler, uv + yOffset).x;

    float scale = 0.5;

    float2 gradient = scale * float2(pr - pl, pt - pb);

    float2 wc = w.sample(fluid_sampler, uv).xy;

    float2 result = wc - gradient;

    //Boundary
    float2 gridValue = uv * screenSize;

    if(gridValue.x <= 1 || gridValue.y <= 1 || gridValue.x >= screenSize.x - 1 || gridValue.y >= screenSize.y - 1) {
        result = float2(0.0);
    }
    return half2(result.x, result.y);
}

fragment half2 scriptedForce(VertexOut in [[stage_in]], texture2d<float> velocity [[texture(0)]],
                             texture2d<float> impulse [[texture(1)]], constant BufferData &data [[buffer(0)]]) {
    constexpr sampler s(filter::nearest);
    return half2(velocity.sample(s, in.textureCoorinates).xy + data.impulseScalar.x * impulse.sample(s, in.textureCoorinates).xy);
}

// Float32 reductions remain on the GPU; presentation consumes them in this command buffer.
kernel void reduceFieldTiles(texture2d<float, access::read> pressure [[texture(0)]],
                             texture2d<float, access::read> velocity [[texture(1)]],
                             texture2d<float, access::read> curl [[texture(2)]],
                             device float4 *partials [[buffer(0)]],
                             uint gid [[thread_position_in_grid]], uint tid [[thread_index_in_threadgroup]],
                             uint group [[threadgroup_position_in_grid]]) {
    threadgroup float4 values[256]; threadgroup float curls[256];
    uint count = pressure.get_width() * pressure.get_height();
    float4 v = float4(0, INFINITY, -INFINITY, 0); float c = 0;
    if (gid < count) {
        uint2 p(gid % pressure.get_width(), gid / pressure.get_width());
        float pressureValue = pressure.read(p).x;
        v = float4(pressureValue, pressureValue, pressureValue, length(velocity.read(p).xy));
        c = abs(curl.read(p).x);
    }
    values[tid] = v; curls[tid] = c; threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 128; stride > 0; stride >>= 1) {
        if (tid < stride) {
            float4 b = values[tid + stride], a = values[tid];
            values[tid] = float4(a.x + b.x, min(a.y, b.y), max(a.z, b.z), max(a.w, b.w));
            curls[tid] = max(curls[tid], curls[tid + stride]);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0) { partials[group * 2] = values[0]; partials[group * 2 + 1] = float4(curls[0], 0, 0, 0); }
}
kernel void reduceFieldStatistics(device const float4 *partials [[buffer(0)]], device float4 &statistics [[buffer(1)]],
                                  constant uint2 &counts [[buffer(2)]], uint tid [[thread_index_in_threadgroup]]) {
    threadgroup float4 values[256]; threadgroup float curls[256];
    float4 a(0, INFINITY, -INFINITY, 0); float c = 0;
    for (uint i = tid; i < counts.x; i += 256) {
        float4 b = partials[i * 2];
        a = float4(a.x + b.x, min(a.y, b.y), max(a.z, b.z), max(a.w, b.w));
        c = max(c, partials[i * 2 + 1].x);
    }
    values[tid] = a; curls[tid] = c; threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 128; stride > 0; stride >>= 1) {
        if (tid < stride) {
            float4 b = values[tid + stride], a = values[tid];
            values[tid] = float4(a.x + b.x, min(a.y, b.y), max(a.z, b.z), max(a.w, b.w));
            curls[tid] = max(curls[tid], curls[tid + stride]);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0) {
        float mean = values[0].x / float(counts.y);
        statistics = float4(mean, max(1e-5f, values[0].w), max(1e-5f, curls[0]),
                            max(1e-5f, max(abs(values[0].y - mean), abs(values[0].z - mean))));
    }
}
// locks.x / locks.y fix the speed / curl extent (Lock); zero keeps the adaptive extent (Auto).
fragment float4 displayField(VertexOut in [[stage_in]], texture2d<float> field [[texture(0)]],
                             constant float4 &stats [[buffer(0)]], constant uint &choice [[buffer(1)]],
                             constant float2 &locks [[buffer(2)]]) {
    constexpr sampler s(filter::nearest);
    float2 value = field.sample(s, in.textureCoorinates).xy;
    float3 color;
    bool clipped = false;
    if (choice == 0) {
        float concentration = max(0.0f, value.x), t = sqrt(concentration / (1 + concentration));
        color = t < 0.5 ? mix(float3(0), float3(0.02, 0.32, 0.85), t * 2) : mix(float3(0.02, 0.32, 0.85), float3(0.8, 1, 1), (t - 0.5) * 2);
    } else if (choice == 2) {
        float extent = locks.x > 0 ? locks.x : stats.y;
        float raw = length(value) / extent, t = saturate(raw);
        clipped = locks.x > 0 && raw > 1;
        color = t < 0.5 ? mix(float3(0.09, 0.02, 0.18), float3(0.02, 0.65, 0.60), t * 2) : mix(float3(0.02, 0.65, 0.60), float3(1, 0.92, 0.20), (t - 0.5) * 2);
    } else {
        // Positive curl is clockwise in downward-positive texture coordinates.
        float extent = locks.y > 0 ? locks.y : stats.z;
        float signedValue = choice == 1 ? (value.x - stats.x) / stats.w : value.x / extent;
        clipped = choice == 3 && locks.y > 0 && abs(signedValue) > 1;
        color = mix(float3(0.88), signedValue < 0 ? float3(0.08, 0.35, 0.85) : float3(0.95, 0.38, 0.06), saturate(abs(signedValue)));
    }
    // Locked scales mark clipped values with dark diagonal stripes instead of hiding them.
    if (clipped && fmod(floor((in.position.x + in.position.y) / 6.0f), 2.0f) == 0) color *= 0.55f;
    return float4(color, 1);
}
struct OverlayOut { float4 position [[position]]; float2 local; float alpha; };
constant float2 quadCorners[6] = {float2(-1,-1), float2(1,-1), float2(-1,1), float2(-1,1), float2(1,-1), float2(1,1)};
vertex OverlayOut arrowVertex(uint vid [[vertex_id]], uint instance [[instance_id]],
                               texture2d<float> velocity [[texture(0)]], constant float4 &p [[buffer(0)]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    uint columns = uint(p.z);
    float2 uv = (float2(instance % columns, instance / columns) + 0.5) / p.zw;
    float2 v = velocity.sample(s, uv).xy; float speed = length(v);
    float2 direction = speed >= 1e-5 ? v / speed : float2(1, 0);
    float2 local = quadCorners[vid];
    float2 offset = (direction * local.x + float2(-direction.y, direction.x) * local.y) * 11 / p.xy;
    float2 xy = (uv + offset) * 2 - 1;
    return {float4(xy.x, -xy.y, 0, 1), local, speed >= 1e-5 ? 1.0f : 0.0f};
}
inline float segmentDistance(float2 p, float2 a, float2 b) {
    float2 v = b - a; return length(p - a - v * saturate(dot(p - a, v) / dot(v, v)));
}
fragment float4 arrowFragment(OverlayOut in [[stage_in]]) {
    float d = min(segmentDistance(in.local, float2(-0.8, 0), float2(0.8, 0)),
                  min(segmentDistance(in.local, float2(0.8, 0), float2(0.3, -0.45)), segmentDistance(in.local, float2(0.8, 0), float2(0.3, 0.45))));
    float alpha = (1 - smoothstep(0.13, 0.18, d)) * in.alpha;
    return float4(float3(1 - smoothstep(0.035, 0.08, d)), alpha);
}

kernel void resetParticles(device float2 *positions [[buffer(0)]], device float2 *history [[buffer(1)]], uint i [[thread_position_in_grid]]) {
    float2 p = 0.1 + 0.8 * float2(i % 16, i / 16) / 15.0;
    positions[i] = p; history[i * 64] = p;
}
kernel void advanceParticles(device float2 *positions [[buffer(0)]], device float2 *history [[buffer(1)]],
                             constant uint &slot [[buffer(2)]], texture2d<float> velocity [[texture(0)]], uint i [[thread_position_in_grid]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 grid(velocity.get_width(), velocity.get_height());
    float2 lower = min(float2(0.5), 1.5 / grid), upper = 1 - lower;
    float2 p = positions[i];
    float2 midpoint = clamp(p + 0.5 * velocity.sample(s, p).xy / grid, lower, upper);
    p = clamp(p + velocity.sample(s, midpoint).xy / grid, lower, upper);
    // Invalid values are deliberately not hidden: regression readback checks finiteness.
    positions[i] = p; history[i * 64 + slot] = p;
}
// Sample rows and columns 1, 5, 9 and 13 of the 16-by-16 seed lattice.
inline uint displayedParticle(uint instance, uint sparse) {
    return sparse ? (1 + 4 * (instance / 4)) * 16 + 1 + 4 * (instance % 4) : instance;
}
vertex OverlayOut particleVertex(uint vid [[vertex_id]], uint i [[instance_id]], device const float2 *positions [[buffer(0)]], constant float4 &p [[buffer(2)]], constant uint &sparse [[buffer(3)]]) {
    float2 local = quadCorners[vid];
    float radius = sparse ? 2.0f : 3.5f;
    float2 xy = (positions[displayedParticle(i, sparse)] + local * radius / p.xy) * 2 - 1;
    return {float4(xy.x, -xy.y, 0, 1), local, 1};
}
fragment float4 particleFragment(OverlayOut in [[stage_in]]) {
    float radius = length(in.local);
    return float4(float3(1 - smoothstep(0.45, 0.65, radius)), 1 - smoothstep(0.85, 1.0, radius));
}
vertex OverlayOut trailVertex(uint vid [[vertex_id]], uint instance [[instance_id]], device const float2 *history [[buffer(1)]], constant float4 &p [[buffer(2)]], constant uint &sparse [[buffer(3)]]) {
    uint count = uint(p.w), segment = instance % (count - 1);
    uint particle = displayedParticle(instance / (count - 1), sparse);
    uint oldest = (uint(p.z) + 64 - count + 1) % 64;
    float2 a = history[particle * 64 + (oldest + segment) % 64];
    float2 b = history[particle * 64 + (oldest + segment + 1) % 64];
    float2 delta = (b - a) * p.xy;
    float lengthPixels = length(delta);
    float2 normal = lengthPixels > 1e-6 ? float2(-delta.y, delta.x) / lengthPixels : float2(0);
    float2 local = quadCorners[vid];
    float along = (local.x + 1) * 0.5;
    float halfWidth = sparse ? 0.75f : 1.5f;
    float2 point = mix(a, b, along) + normal * local.y * halfWidth / p.xy;
    float2 xy = point * 2 - 1;
    float alpha = sparse ? 0.35f * (float(segment) + along) / float(count - 1)
                         : 0.1f + 0.65f * float(segment + 1) / float(count - 1);
    return {float4(xy.x, -xy.y, 0, 1), local, lengthPixels > 1e-6 ? alpha : 0.0f};
}
fragment float4 trailFragment(OverlayOut in [[stage_in]]) {
    float d = abs(in.local.y);
    return float4(float3(1 - smoothstep(0.3, 0.7, d)), in.alpha * (1 - smoothstep(0.7, 1.0, d)));
}

// Same layout as StartingOutlineSegment in ExperimentRecipes.swift.
struct StartingOutlineSegment {
    float2 start;
    float2 end;
    float2 startMiter;
    float2 endMiter;
    float distanceAtStart;
    float contourLength;
};

struct StartingOutlineOut {
    float4 position [[position]];
    float2 local;
    float distanceAtStart [[flat]];
    float period [[flat]];
};

vertex StartingOutlineOut startingOutlineVertex(
    uint vid [[vertex_id]], uint instance [[instance_id]],
    const device StartingOutlineSegment *segments [[buffer(0)]],
    constant float2 &pointSize [[buffer(1)]]) {
    StartingOutlineSegment segment = segments[instance];
    float2 corner = quadCorners[vid];
    float across = corner.y * 1.5f;
    bool atEnd = corner.x > 0;
    float scale = min(pointSize.x, pointSize.y);
    float2 center = atEnd ? segment.end : segment.start;
    float2 miter = atEnd ? segment.endMiter : segment.startMiter;
    float2 uv = center + miter * across / scale;
    float along = atEnd ? distance(segment.start, segment.end) * scale : 0;

    // Fit a whole number of dashes around each contour so the seam joins.
    float perimeter = segment.contourLength * scale;
    float period = perimeter / max(1.0f, round(perimeter / 8.0f));
    return {float4(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1), float2(along, across),
            segment.distanceAtStart * scale, period};
}

fragment float4 startingOutlineFragment(StartingOutlineOut in [[stage_in]]) {
    float phase = (in.distanceAtStart + in.local.x) / in.period;
    float distanceToDash = abs(fract(phase + 0.5f) - 0.5f) * in.period;
    float edge = max(abs(in.local.y), distanceToDash - in.period * 0.27f);
    float core = 1.0f - smoothstep(0.25f, 0.75f, edge);
    float alpha = 1.0f - smoothstep(0.75f, 1.5f, edge);
    return float4(float3(mix(0.06f, 0.83f, core)), alpha * 0.65f);
}

// MARK: Fluid Lab probe

// GPU ABI: matches ProbeRequestData in ProbeSampler.swift.
struct ProbeRequestData { uint2 cell; uint slot; uint padding; };
// GPU ABI: matches ProbeRawSample in LabInspection.swift (56-byte stride). Storage components:
// +x right, +y down; `top` is row − 1. Edge neighbours are clamped and rejected on the CPU.
struct ProbeResult {
    float2 centre; float2 left; float2 right; float2 top; float2 bottom;
    float curl; float speedMaximum; float curlExtent; uint valid;
};

// Reads cell centres exactly from the current velocity and the matching final curl.
kernel void sampleProbe(texture2d<float, access::read> velocity [[texture(0)]],
                        texture2d<float, access::read> curl [[texture(1)]],
                        device const float4 &statistics [[buffer(0)]],
                        device ProbeResult *results [[buffer(1)]],
                        constant ProbeRequestData &request [[buffer(2)]],
                        uint gid [[thread_position_in_grid]]) {
    if (gid != 0) return;
    uint2 size(velocity.get_width(), velocity.get_height());
    uint2 c = min(request.cell, size - 1);
    ProbeResult result;
    result.centre = velocity.read(c).xy;
    result.left = velocity.read(uint2(c.x > 0 ? c.x - 1 : 0, c.y)).xy;
    result.right = velocity.read(uint2(min(c.x + 1, size.x - 1), c.y)).xy;
    result.top = velocity.read(uint2(c.x, c.y > 0 ? c.y - 1 : 0)).xy;
    result.bottom = velocity.read(uint2(c.x, min(c.y + 1, size.y - 1))).xy;
    result.curl = curl.read(c).x;
    result.speedMaximum = statistics.y;
    result.curlExtent = statistics.z;
    result.valid = 1;
    results[request.slot] = result;
}

// GPU ABI: matches ProbeGlyph in FieldVisualization.swift (48-byte stride).
// kind: 0 live wheel, 1 velocity arrow, 2 pinned wheel, 3 sampling ring.
struct ProbeGlyph {
    float2 centre; float2 direction; float length; float radius; float phase; float spin;
    uint kind; float alpha; float2 padding;
};
struct ProbeGlyphOut {
    float4 position [[position]];
    float2 local;
    uint kind [[flat]];
    float length [[flat]];
    float radius [[flat]];
    float phase [[flat]];
    float spin [[flat]];
    float alpha [[flat]];
};
vertex ProbeGlyphOut probeGlyphVertex(uint vid [[vertex_id]], uint instance [[instance_id]],
                                      const device ProbeGlyph *glyphs [[buffer(0)]],
                                      constant float2 &pointSize [[buffer(1)]]) {
    ProbeGlyph g = glyphs[instance];
    float2 corner = quadCorners[vid];
    float2 local, offset;
    if (g.kind == 1) {
        float2 d = g.direction, n = float2(-d.y, d.x);
        float along = mix(-4.0f, g.length + 8.0f, (corner.x + 1) * 0.5f);
        float across = corner.y * 8.0f;
        local = float2(along, across);
        offset = d * along + n * across;
    } else {
        local = corner * (g.radius + 12);
        offset = local;
    }
    float2 uv = g.centre + offset / pointSize;
    return {float4(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1), local, g.kind, g.length, g.radius, g.phase, g.spin, g.alpha};
}
// Local coordinates are points with +y down. Positive spin is anticlockwise on screen.
fragment float4 probeGlyphFragment(ProbeGlyphOut in [[stage_in]]) {
    float2 p = in.local;
    float3 ink = float3(1);
    float d;
    if (in.kind == 1) {
        float L = in.length;
        d = min(segmentDistance(p, float2(0), float2(L, 0)),
                min(segmentDistance(p, float2(L, 0), float2(L - 6, -4.5)), segmentDistance(p, float2(L, 0), float2(L - 6, 4.5))));
    } else {
        float R = in.radius, r = length(p);
        d = abs(r - R);
        if (in.kind == 2) d = min(d, abs(r - R + 3.5f));
        if (in.kind != 3) {
            // Three spokes turned anticlockwise by the illustrative phase.
            for (int k = 0; k < 3; ++k) {
                float a = in.phase + float(k) * 2.0943951f + 1.5707963f;
                d = min(d, segmentDistance(p, float2(0), float2(cos(a), -sin(a)) * R));
            }
            float s = in.spin;
            if (abs(s) > 0.00025f) {
                // Static signed arc with a chevron at its leading end.
                float sign = s > 0 ? 1.0f : -1.0f, arcRadius = R + 6, start = 0.5235988f, span = 4.1887902f;
                float theta = atan2(-p.y, p.x);
                float rel = fract((sign * (theta - start)) / 6.2831853f) * 6.2831853f;
                if (rel <= span) d = min(d, abs(length(p) - arcRadius));
                float endAngle = start + sign * span;
                float2 e = float2(cos(endAngle), -sin(endAngle)) * arcRadius;
                float2 tangent = sign * float2(-sin(endAngle), -cos(endAngle));
                float2 radial = normalize(e);
                d = min(d, min(segmentDistance(p, e, e - tangent * 5 + radial * 4), segmentDistance(p, e, e - tangent * 5 - radial * 4)));
                ink = s > 0 ? float3(0.45, 0.70, 1.0) : float3(1.0, 0.62, 0.25);
            }
        }
        if (in.kind == 3) ink = float3(0.8);
    }
    float core = 1 - smoothstep(0.9f, 1.6f, d);
    float halo = 1 - smoothstep(2.2f, 3.2f, d);
    float alpha = max(core, halo * 0.8f) * in.alpha;
    if (alpha <= 0.001f) discard_fragment();
    return float4(ink * core / max(core, halo * 0.8f + 1e-4f), alpha);
}
