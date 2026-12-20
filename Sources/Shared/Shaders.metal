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

// Prescribed field: validated postfix bytecode, never source text.
inline float expressionValue(constant float4 *code, uint count, float2 p, float t) {
    float stack[32]; uint n=0;
    for (uint i=0;i<count;i++) {
        uint k=uint(code[i].x);
        float b=k>=4 ? stack[--n] : 0;
        float a=(k>=4 && k<=7) ? stack[--n] : 0;
        float v=0;
        switch (k) {
            case 0: v=code[i].y; break;
            case 1: v=p.x; break;
            case 2: v=p.y; break;
            case 3: v=t; break;
            case 4: v=a+b; break;
            case 5: v=a-b; break;
            case 6: v=a*b; break;
            case 7: v=a/b; break;
            case 8: v=-b; break;
            case 9: v=sin(b); break;
            case 10: v=cos(b); break;
            case 11: v=exp(b); break;
            case 12: v=1; for (int j=0;j<int(code[i].y);j++) v*=b; break;
        }
        stack[n++]=v;
    }
    return stack[0];
}
// xy velocity, z streamfunction with the teaching sign.
inline float3 prescribedAt(float2 p,float t,constant float4 *code,float4 cfg) {
    switch (int(cfg.x)) {
        case 0: return float3(-p.y,p.x,-dot(p,p)*0.5f);
        case 1: return float3(p.x,-p.y,p.x*p.y);
        case 2: return float3(0.25f,0,p.y*0.25f);
        case 3: case 4: {
            float b=cfg.x==4 ? 0.25f*sin(M_PI_F*t/5) : 0;
            float x=M_PI_F*(p.x+b*p.x*(p.x-2)), y=M_PI_F*p.y;
            return 0.1f*float3(-M_PI_F*sin(x)*cos(y),M_PI_F*(1+2*b*(p.x-1))*cos(x)*sin(y),-sin(x)*sin(y));
        }
        default: return float3(expressionValue(code,uint(cfg.y),p,t),expressionValue(code+uint(cfg.y),uint(cfg.z),p,t),0);
    }
}
kernel void prescribedGrid(texture2d<float,access::write> dest [[texture(0)]],
                            constant float4 *code [[buffer(0)]],constant float4 &cfg [[buffer(1)]],
                            uint2 i [[thread_position_in_grid]]) {
    float2 p=(float2(i)+0.5f)/128-(dest.get_height()==128 ? 0.f : 1.f);
    dest.write(float4(prescribedAt(p,cfg.w,code,cfg),1),i);
}
inline float prescribedPatch(float2 uv) {
    return float(distance(uv,float2(0.615f,0.5f))<0.075f);
}
kernel void prescribedDye(texture2d<float> src [[texture(0)]], texture2d<float,access::write> dest [[texture(1)]],
                          constant float4 *code [[buffer(0)]],constant float4 &cfg [[buffer(1)]],
                          constant float &h [[buffer(2)]],uint2 i [[thread_position_in_grid]]) {
    constexpr sampler s(filter::linear,address::clamp_to_zero);
    float2 uv=(float2(i)+0.5f)/float2(dest.get_width(),dest.get_height());
    bool gyre=dest.get_width()!=dest.get_height();
    float2 size=float2(2,gyre ? 1 : 2), p=uv*size-(gyre ? 0.f : 1.f);
    float value=prescribedPatch(uv);
    if (h!=0) {
        float2 v=prescribedAt(p,cfg.w,code,cfg).xy;
        float2 mid=clamp(p-h*0.5f*v,p-uv*size,p+(1-uv)*size);
        float2 back=uv-h*prescribedAt(mid,cfg.w-h*0.5f,code,cfg).xy/size;
        value=src.sample(s,back).x;
    }
    dest.write(float4(value),i);
}
// Explicit five-point heat step, zero normal flux. λ = κ Δt / Δx² = 1/8.
kernel void prescribedDiffuse(texture2d<float,access::read> src [[texture(0)]],
                              texture2d<float,access::write> dst [[texture(1)]],uint2 p [[thread_position_in_grid]]) {
    uint2 hi=uint2(src.get_width(),src.get_height())-1;
    uint2 x=uint2(1,0), y=uint2(0,1);
    float sum=src.read(max(x,p)-x).x+src.read(min(hi,p+x)).x+
              src.read(max(y,p)-y).x+src.read(min(hi,p+y)).x;
    dst.write(float4(0.5f*src.read(p).x+0.125f*sum),p);
}
kernel void prescribedError(texture2d<float,access::read> dye [[texture(0)]], device float2 *out [[buffer(0)]],
                             uint i [[thread_position_in_grid]]) {
    float2 sum=0;
    uint2 size=uint2(dye.get_width(),dye.get_height());
    for (uint k=i;k<size.x*size.y;k+=1024) {
        uint2 p=uint2(k%size.x,k/size.x);
        float original=prescribedPatch((float2(p)+0.5f)/float2(size));
        sum+=float2(abs(dye.read(p).x-original),original);
    }
    out[i]=sum;
}

fragment float4 prescribedImage(VertexOut in [[stage_in]], texture2d<float> grid [[texture(0)]],
                                texture2d<float> dye [[texture(1)]],constant float4 &view [[buffer(0)]]) {
    constexpr sampler s(filter::nearest,address::clamp_to_edge);
    float2 uv=float2(in.textureCoorinates.x,1-in.textureCoorinates.y)+view.xy;
    float2 size=float2(grid.get_width(),grid.get_height());
    float3 f=grid.sample(s,uv).xyz;
    float2 dx=(grid.sample(s,uv+float2(1,0)/size).xy-grid.sample(s,uv-float2(1,0)/size).xy)*64;
    float2 dy=(grid.sample(s,uv+float2(0,1)/size).xy-grid.sample(s,uv-float2(0,1)/size).xy)*64;
    float curl=dx.y-dy.x;
    float w=(dx.x-dy.y)*(dx.x-dy.y)+(dx.y+dy.x)*(dx.y+dy.x)-curl*curl;
    float value=view.z==0 ? length(f.xy) : view.z==1 ? curl/3 : view.z==2 ? w/8 : dye.sample(s,uv).x;
    float3 c=mix(float3(0.025,0.065,0.14),value<0 ? float3(0.26,0.65,1) : float3(1,0.57,0.16),saturate(abs(value)));
    float line=f.z*(size.y==128 ? 40 : 8);
    if (view.w>0 && abs(line-round(line))<max(0.002f,fwidth(line)*0.8f)) c=mix(c,float3(0.75,0.9,1),0.6f);
    float2 cell=uv*size, centre=(floor(cell/16)+0.5f)*16;
    float2 v=grid.sample(s,centre/size).xy;
    float2 axis=v/max(1e-8f,length(v)), r=cell-centre;
    float along=dot(r,axis), across=abs(dot(r,float2(-axis.y,axis.x)));
    if (length(v)>1e-6f && abs(along)<5 && (across<0.28f || (along>2 && across<(5-along)*0.65f))) c=float3(0.88,0.95,1);
    if (view.z==3 && abs(length(uv-float2(0.615f,0.5f))-0.075f)<0.0015f) c=1;
    if (any(uv<0) || any(uv>1)) c=0.015f;
    return float4(c,1);
}
struct ParcelOut { float4 position [[position]]; float kind; };
vertex ParcelOut parcelVertex(constant float4 *points [[buffer(0)]],constant float2 &size [[buffer(1)]],
                              uint vid [[vertex_id]],uint id [[instance_id]]) {
    float4 p=points[id];
    float2 corner=float2(vid&1,vid>>1)*2-1;
    return {float4(2*p.xy-1+corner*p.z/size,0,1),p.w};
}
fragment float4 parcelColor(ParcelOut in [[stage_in]]) {
    if (in.kind==3) return float4(0.72,0.54,1,1);
    if (in.kind==4) return float4(0.25,0.8,1,1);
    if (in.kind==5) return float4(1,0.95,0.2,1);
    return in.kind==0 ? float4(0.1,1,0.76,1) : in.kind==1 ? float4(1,0.25,0.57,1) : float4(1);
}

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

// The same nearest resample for the single-precision (r32Float) pressure slab.
fragment float4 resampleScalar(VertexOut fragmentIn [[stage_in]], texture2d<float, access::sample> oldField [[texture(0)]]) {
    constexpr sampler clampedSampler(coord::normalized, address::clamp_to_edge, filter::nearest);
    return float4(oldField.sample(clampedSampler, fragmentIn.textureCoorinates).x, 0, 0, 0);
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

// Red-black successive over-relaxation for the pressure Poisson equation: the same compact Laplacian,
// edge clamp and warm start as plain Jacobi, but each pass updates only one colour of a checkerboard
// from the freshly updated other colour, and over-relaxes by `pressureRelaxation`. This removes the
// large-scale divergence that Jacobi leaves behind in the same number of passes.
// Pressure is stored in single precision (r32Float): lesson pressures reach |p| ≈ 13, where half-precision
// spacing (≈ 8e−3) would dominate the divergence the correction leaves behind.
// Warm-started over-relaxation is stable only with enough passes per step: (ω − 1)^(passes/2) must stay
// below 1/3, about 21 passes at ω = 1.9 (docs/verification/fluid-lab/INVESTIGATION-PRESSURE.md).
constant float pressureRelaxation = 1.9;

static float4 redBlackPressure(VertexOut fragmentIn, texture2d<float, access::sample> x, texture2d<float, access::sample> b,
                              constant BufferData &bufferData, uint colour) {
    constexpr sampler fluid_sampler(filter::nearest);
    float2 uv = fragmentIn.textureCoorinates;
    float centre = x.sample(fluid_sampler, uv).x;
    uint2 cell = uint2(fragmentIn.position.xy);
    if (((cell.x + cell.y) & 1) != colour) return float4(centre, 0, 0, 0);

    float2 xOffset = float2(bufferData.offsets.x, 0.0);
    float2 yOffset = float2(0.0, bufferData.offsets.y);
    float xl = x.sample(fluid_sampler, uv - xOffset).x;
    float xr = x.sample(fluid_sampler, uv + xOffset).x;
    float xb = x.sample(fluid_sampler, uv - yOffset).x;
    float xt = x.sample(fluid_sampler, uv + yOffset).x;
    float gaussSeidel = (xl + xr + xb + xt - b.sample(fluid_sampler, uv).x) / 4;
    return float4(centre + pressureRelaxation * (gaussSeidel - centre), 0, 0, 0);
}

fragment float4 pressureRed(VertexOut fragmentIn [[stage_in]], texture2d<float, access::sample> x [[texture(0)]],
                           texture2d<float, access::sample> b [[texture(1)]], constant BufferData &bufferData [[buffer(0)]]) {
    return redBlackPressure(fragmentIn, x, b, bufferData, 0);
}

fragment float4 pressureBlack(VertexOut fragmentIn [[stage_in]], texture2d<float, access::sample> x [[texture(0)]],
                             texture2d<float, access::sample> b [[texture(1)]], constant BufferData &bufferData [[buffer(0)]]) {
    return redBlackPressure(fragmentIn, x, b, bufferData, 1);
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
                             texture2d<float, access::read> dye [[texture(3)]],
                             texture2d<float, access::read> velocity [[texture(1)]],
                             texture2d<float, access::read> curl [[texture(2)]],
                             device float4 *partials [[buffer(0)]],
                             uint gid [[thread_position_in_grid]], uint tid [[thread_index_in_threadgroup]],
                             uint group [[threadgroup_position_in_grid]]) {
    threadgroup float4 values[256]; threadgroup float2 curls[256];
    uint count = pressure.get_width() * pressure.get_height();
    float4 v = float4(0, INFINITY, -INFINITY, 0); float2 c = 0;
    if (gid < count) {
        uint2 p(gid % pressure.get_width(), gid / pressure.get_width());
        float pressureValue = pressure.read(p).x;
        v = float4(pressureValue, pressureValue, pressureValue, length(velocity.read(p).xy));
        c = float2(abs(curl.read(p).x),is_null_texture(dye) ? 0.f : max(0.f,dye.read(p).x));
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
    if (tid == 0) { partials[group * 2] = values[0]; partials[group * 2 + 1] = float4(curls[0], 0, 0); }
}
kernel void reduceFieldStatistics(device const float4 *partials [[buffer(0)]], device float4 *statistics [[buffer(1)]],
                                  constant uint2 &counts [[buffer(2)]], uint tid [[thread_index_in_threadgroup]]) {
    threadgroup float4 values[256]; threadgroup float2 curls[256];
    float4 a(0, INFINITY, -INFINITY, 0); float2 c = 0;
    for (uint i = tid; i < counts.x; i += 256) {
        float4 b = partials[i * 2];
        a = float4(a.x + b.x, min(a.y, b.y), max(a.z, b.z), max(a.w, b.w));
        c = max(c, partials[i * 2 + 1].xy);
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
        statistics[0] = float4(mean, max(1e-5f, values[0].w), max(1e-5f, curls[0].x),
                            max(1e-5f, max(abs(values[0].y - mean), abs(values[0].z - mean))));
        statistics[1] = float4(curls[0].y,0,0,0);
    }
}
// locks.x / locks.y fix the speed / curl extent (Lock); zero keeps the adaptive extent (Auto).
// uniforms: x speed lock, y curl lock (0 = Auto), z display style (0 plain, 1 ink, 2 engraved),
// w locked contour extent (0 = no contours). Textures: 0 field, 1 final curl, 2 LIC (engraved only).
fragment float4 displayField(VertexOut in [[stage_in]], texture2d<float> field [[texture(0)]],
                             texture2d<float> curlField [[texture(1)]], texture2d<float> lic [[texture(2)]],
                             constant float4 &stats [[buffer(0)]], constant uint &choice [[buffer(1)]],
                             constant float4 &uniforms [[buffer(2)]]) {
    constexpr sampler s(filter::nearest);
    float2 locks = uniforms.xy;
    uint style = uint(uniforms.z);
    float2 value = field.sample(s, in.textureCoorinates).xy;
    float3 color;
    bool clipped = false;
    if (choice == 0 && style == 1) {
        // Ink: a luminous transfer function for looking, never used for readings.
        float concentration = max(0.0f, value.x), t = 1 - exp(-2.4f * concentration);
        color = t < 0.35 ? mix(float3(0.01, 0.0, 0.04), float3(0.42, 0.06, 0.62), t / 0.35)
              : t < 0.75 ? mix(float3(0.42, 0.06, 0.62), float3(1.0, 0.48, 0.18), (t - 0.35) / 0.4)
              : mix(float3(1.0, 0.48, 0.18), float3(1.0, 0.97, 0.86), (t - 0.75) / 0.25);
    } else if (choice == 0) {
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
    if (style == 2) {
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        float l = saturate((lic.sample(smooth, in.textureCoorinates).x - 0.5f) * 3.2f + 0.5f);
        color *= 0.42f + 1.05f * l;
    }
    // Signed curl contours at ±25/50/75% of a locked symmetric range. Pixelwise level tests are
    // deterministic, saddles included; a zero field has no crossings and draws nothing.
    float extent = uniforms.w;
    if (extent > 0) {
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        float w = -curlField.sample(smooth, in.textureCoorinates).x;    // mathematical curl, y up
        float width = max(fwidth(w), 1e-9f);
        // Visit only levels that can lie within 1.3 line widths of w (usually none or one), in the
        // same order as all six: +25, +50, +75%, then -25, -50, -75%.
        // Quotients are clamped to [-8, 8] before integer conversion (empty ranges stay empty);
        // a non-finite input falls back to testing all six levels.
        float spacing = 0.25f * extent, reach = 1.3f * width;
        auto bound = [&](float q) { return int(clamp(q, -8.0f, 8.0f)); };
        int2 above = int2(max(1, bound(ceil((w - reach) / spacing - 0.01f))), min(3, bound(floor((w + reach) / spacing + 0.01f))));
        int2 below = int2(max(1, bound(ceil((-w - reach) / spacing - 0.01f))), min(3, bound(floor((-w + reach) / spacing + 0.01f))));
        if (!isfinite(w) || !isfinite(reach) || !isfinite(spacing)) { above = int2(1, 3); below = int2(1, 3); }
        for (int k = 0; k < 6; k++) {
            int m = k % 3 + 1;
            int2 range = k < 3 ? above : below;
            if (m < range.x || m > range.y) continue;
            float level = (k < 3 ? 1.0f : -1.0f) * 0.25f * float(k % 3 + 1) * extent;
            float d = abs(w - level) / width;
            if (d < 1.3f) {
                bool positive = level > 0;
                bool gap = !positive && fmod(floor((in.position.x + in.position.y) / 5.0f), 2.0f) == 0;
                float a = (1 - smoothstep(0.55f, 1.3f, d)) * (gap ? 0.0f : 1.0f);
                color = mix(color, positive ? float3(0.05, 0.22, 0.95) : float3(0.95, 0.42, 0.02), a);
            }
        }
    }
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

// 64 partial reductions. Shift dye by one stored sample before squaring so
// a uniform field has exactly zero variance even after Float accumulation.
kernel void historyMoments(texture2d<float,access::read> velocity [[texture(0)]],
                           texture2d<float,access::read> curl [[texture(1)]],
                           texture2d<float,access::read> dye [[texture(2)]],
                           device float4 *out [[buffer(0)]], device const float4 *nodes [[buffer(1)]],
                           constant uint *indices [[buffer(2)]], constant uint2 &params [[buffer(3)]],
                           uint tid [[thread_index_in_threadgroup]], uint g [[threadgroup_position_in_grid]],
                           uint lane [[thread_index_in_simdgroup]], uint simd [[simdgroup_index_in_threadgroup]],
                           uint blocks [[simdgroups_per_threadgroup]]) {
    threadgroup float4 sums[32], extra[32];
    uint w=velocity.get_width(), h=velocity.get_height();
    float4 a=0, b=0;
    float origin=dye.read(uint2(0)).x;
    for (uint k=g*256+tid; k<w*h; k+=params.x*256) {
        uint2 c=uint2(k%w,k/w);
        float2 v=velocity.read(c).xy;
        float omega=curl.read(c).x, d=dye.read(c).x, shifted=d-origin;
        float speed2=dot(v,v);
        float div=0;
        if (c.x && c.y && c.x+1<w && c.y+1<h)
            div=abs(velocity.read(c+uint2(1,0)).x-velocity.read(c-uint2(1,0)).x
                    +velocity.read(c+uint2(0,1)).y-velocity.read(c-uint2(0,1)).y)*0.5f;
        a+=float4(speed2,omega*omega,d,div);
        b.xy=max(b.xy,float2(speed2,div));
        b.zw+=float2(shifted,shifted*shifted);
    }
    a=simd_sum(a);
    b=float4(simd_max(b.xy),simd_sum(b.zw));
    if (!lane) { sums[simd]=a; extra[simd]=b; }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (!simd) {
        a=simd_sum(lane<blocks ? sums[lane] : float4(0));
        b=lane<blocks ? extra[lane] : float4(0);
        b=float4(simd_max(b.xy),simd_sum(b.zw));
        if (!lane) { out[2*g]=a; out[2*g+1]=b; }
    }
    if (g==0 && tid<params.y) out[2*params.x+tid]=nodes[indices[tid]];
}

// Quantitative fields: x = quantity, y = fixed extent or zero, z = level
// count, w = explicit interval or zero. Grid coordinates are cell indices.
inline float scienceValue(texture2d<float,access::read> t, uint2 p, uint kind, float mean) {
    float2 v=t.read(p).xy;
    if (kind==0) return max(0.f,v.x);
    if (kind==1) return v.x-mean;
    if (kind==2) return length(v);
    if (kind==3) return -v.x;
    if (!p.x || !p.y || p.x+1>=t.get_width() || p.y+1>=t.get_height()) return 0;
    float2 dx=(t.read(p+uint2(1,0)).xy-t.read(p-uint2(1,0)).xy)*0.5f;
    float2 dy=(t.read(p+uint2(0,1)).xy-t.read(p-uint2(0,1)).xy)*0.5f;
    // Reflect both the vertical component and coordinate for y-up.
    float normal=dx.x-dy.y, shear=-dx.y-dy.x, omega=dy.x-dx.y;
    return normal*normal+shear*shear-omega*omega;
}
kernel void scienceMaximum(texture2d<float,access::read> t [[texture(0)]], device const float4 &stats [[buffer(0)]],
                           constant float4 &cfg [[buffer(1)]], device atomic_uint *out [[buffer(2)]],
                           uint2 p [[thread_position_in_grid]], uint lane [[thread_index_in_simdgroup]]) {
    float m=simd_max(abs(scienceValue(t,p,uint(cfg.x),stats.x)));
    if (!lane) atomic_fetch_max_explicit(out,as_type<uint>(m),memory_order_relaxed);
}
inline bool signedScience(float k) { return k!=0 && k!=2; }
inline float scienceLevel(float4 cfg,float extent,uint i) {
    bool two=signedScience(cfg.x);
    uint j=two ? i/2+1 : i+1;
    float step=cfg.w>0 ? cfg.w : extent/(cfg.z*(two ? 0.5f : 1.f)+1);
    return (two && (i&1) ? -1.f : 1.f)*step*j;
}
// Clockwise corners TL TR BR BL. Equality is high. Edges always
// interpolate left-to-right or top-to-bottom, including across tiles.
inline uint marchCell(float4 f,thread float4 *lines) {
    bool4 h=f>=0;
    if (all(h) || !any(h)) return 0;
    // Keep the four intersections in registers. Only crossing edges divide.
    bool4 hit=h!=h.yzwx;
    float4 t=f.xywx/select(float4(1),f.xywx-f.yzzw,hit);
    float2 top=float2(t.x,0), right=float2(1,t.y), bottom=float2(t.z,1), left=float2(0,t.w);
    if (all(hit)) {
        bool flip=f.x*f.z < f.y*f.w;
        lines[0]=float4(top,flip ? left : right);
        lines[1]=float4(bottom,flip ? right : left);
        return 2;
    }
    lines[0]=float4(hit.x ? top : hit.y ? right : bottom,
                    hit.w ? left : hit.z ? bottom : right);
    return 1;
}
inline float4 scienceCorners(texture2d<float,access::read> t,uint2 p,uint kind,float mean) {
    return float4(scienceValue(t,p,kind,mean),scienceValue(t,p+uint2(1,0),kind,mean),
                  scienceValue(t,p+1,kind,mean),scienceValue(t,p+uint2(0,1),kind,mean));
}
// Only paused label candidates are materialized, bounded independently of grid size.
kernel void scienceSegments(texture2d<float,access::read> t [[texture(0)]], device const float4 &stats [[buffer(0)]],
                            constant float4 &cfg [[buffer(1)]], device atomic_uint *out [[buffer(2)]],
                            uint2 p [[thread_position_in_grid]]) {
    uint border=cfg.x==4 ? 1 : 0;
    if (any(p<border) || any(p+1+border>=uint2(t.get_width(),t.get_height()))) return;
    float extent=cfg.y>0 ? cfg.y : as_type<float>(atomic_load_explicit(out,memory_order_relaxed));
    float4 f=scienceCorners(t,p,uint(cfg.x),stats.x);
    for (uint i=0;i<uint(cfg.z);i++) {
        float level=scienceLevel(cfg,extent,i);
        if (abs(level)>extent) break;
        float4 lines[2];
        uint n=marchCell(f-level,lines);
        for (uint j=0;j<n;j++) {
            uint k=atomic_fetch_add_explicit(out+1,1u,memory_order_relaxed);
            if (k>=8192) return;
            device float4 *dst=reinterpret_cast<device float4 *>(out)+1+2*k;
            dst[0]=lines[j]+float4(float2(p),float2(p))+0.5f;
            dst[1]=float4(level,0,0,0);
        }
    }
}
// Sequential dye can gather all four corners in one texture instruction.
// Metal gather returns BL, BR, TR, TL. Convert to clockwise order.
fragment float4 scienceDye(VertexOut in [[stage_in]],texture2d<float> t [[texture(0)]],
                            constant float4 &cfg [[buffer(1)]],device const float &peak [[buffer(2)]]) {
    constexpr sampler s(coord::normalized,address::clamp_to_edge,filter::nearest);
    float2 grid=float2(t.get_width(),t.get_height()), pos=in.textureCoorinates*grid-0.5f;
    float2 pixel=max(fwidth(pos),float2(1e-6f));
    float extent=cfg.y>0 ? cfg.y : (peak>0 ? peak : 1);
    // Reuse the gathered nearest corner for colour, including clamped borders.
    float4 f=max(0.f,t.gather(s,(floor(pos)+1)/grid).wzyx);
    float2 local=fract(pos);
    float value=local.y<0.5f ? (local.x<0.5f ? f.x : f.y) : (local.x<0.5f ? f.w : f.z);
    float3 color=mix(float3(0.015,0.04,0.16),float3(0.94,0.95,0.32),saturate(value/extent));
    if (value>extent && (uint((in.position.x+in.position.y)/5)&1)) color*=0.35f;
    if (cfg.z==0 || any(pos<0) || any(pos>=grid-1)) return float4(color,1);
    float interval=cfg.w>0 ? cfg.w : extent/(cfg.z+1);
    float hi=max(max(f.x,f.y),max(f.z,f.w));
    if (hi<interval) return float4(color,1);
    float lo=min(min(f.x,f.y),min(f.z,f.w));
    uint first=uint(clamp(floor(lo/interval-0.0001f),0.f,32.f));
    uint last=uint(clamp(floor(hi/interval+0.0001f),0.f,cfg.z));
    for (uint k=first;k<last;k++) {
        float level=interval*float(k+1);
        if (level>extent) break;
        float4 lines[2];
        uint n=marchCell(f-level,lines);
        for (uint j=0;j<n;j++) {
            float2 d=(lines[j].zw-lines[j].xy)/pixel, r=(fract(pos)-lines[j].xy)/pixel;
            float dist=length(r-d*saturate(dot(r,d)/max(dot(d,d),1e-12f)));
            color=mix(color,float3(0.02),1-smoothstep(0.65f,1.45f,dist));
        }
    }
    return float4(color,1);
}
fragment float4 scienceDisplay(VertexOut in [[stage_in]],texture2d<float,access::read> t [[texture(0)]],
                               device const float4 &stats [[buffer(0)]], constant float4 &cfg [[buffer(1)]],
                               device const float &peak [[buffer(2)]]) {
    uint2 size=uint2(t.get_width(),t.get_height());
    float2 xy=in.textureCoorinates*float2(size);
    uint2 cell=min(uint2(xy),size-1);
    uint kind=uint(cfg.x);
    float extent=cfg.y>0 ? cfg.y : (peak>0 ? peak : 1);
    float value=scienceValue(t,cell,kind,stats.x);
    float a=saturate(abs(value)/extent);
    float3 blue=float3(0.04,0.32,0.84), orange=float3(0.96,0.36,0.03);
    float3 color=signedScience(cfg.x) ? mix(float3(0.92),((value>0)==(kind==3)) ? blue : orange,a)
                                     : mix(float3(0.015,0.04,0.16),float3(0.94,0.95,0.32),a);
    if (abs(value)>extent && (uint((in.position.x+in.position.y)/5)&1)) color*=0.35f;
    float2 pixel=max(fwidth(xy),float2(1e-6f));
    float2 pos=xy-0.5f;
    float border=kind==4 ? 1 : 0;
    if (kind==4 && (any(cell==0) || any(cell==size-1))) return float4(0.2,0.2,0.2,1);
    if (cfg.z>0 && all(pos>=border) && all(pos<float2(size)-1-border)) {
        float4 f=scienceCorners(t,uint2(pos),kind,stats.x);
        // A bilinear patch cannot leave its corner range. Cull entire
        // plateaus and visit only potentially crossing level magnitudes.
        float lo=min(min(f.x,f.y),min(f.z,f.w)), hi=max(max(f.x,f.y),max(f.z,f.w));
        if (lo==hi) return float4(color,1);
        float interval=scienceLevel(cfg,extent,0);
        float nearest=lo>0 ? lo : max(-hi,0.f);
        float farthest=max(abs(lo),abs(hi));
        if (farthest<interval) return float4(color,1);
        uint stride=signedScience(cfg.x) ? 2 : 1;
        uint first=uint(clamp(ceil(nearest/interval-0.0001f)-1,0.f,32.f))*stride;
        uint last=uint(clamp(floor(farthest/interval+0.0001f),0.f,32.f))*stride;
        for (uint i=first;i<min(last,uint(cfg.z));i++) {
            float level=scienceLevel(cfg,extent,i);
            if (abs(level)>extent) break;
            float4 lines[2];
            uint n=marchCell(f-level,lines);
            for (uint j=0;j<n;j++) {
                float2 d=(lines[j].zw-lines[j].xy)/pixel, r=(fract(pos)-lines[j].xy)/pixel;
                float dist=length(r-d*saturate(dot(r,d)/max(dot(d,d),1e-12f)));
                if (level<0 && (uint((in.position.x+in.position.y)/6)&1)) continue;
                color=mix(color,float3(0.02),1-smoothstep(0.65f,1.45f,dist));
            }
        }
    }
    return float4(color,1);
}

kernel void inkTotals(texture2d<float,access::read> dye [[texture(0)]], device float4 *out [[buffer(0)]],
                      uint gid [[thread_position_in_grid]], uint tid [[thread_index_in_threadgroup]],
                      uint group [[threadgroup_position_in_grid]], uint stride [[threads_per_grid]]) {
    float3 total=0;
    uint w=dye.get_width();
    for (uint k=gid;k<w*dye.get_height();k+=stride) {
        float2 ab=max(0.f,dye.read(uint2(k%w,k/w)).xy);
        total+=float3(ab,min(ab.x,ab.y));
    }
    threadgroup float3 sums[256];
    sums[tid]=total;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint n=128;n;n/=2) {
        if (tid<n) sums[tid]+=sums[tid+n];
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (!tid) out[group]=float4(sums[0],0);
}
inline float3 inkLight(float2 ab) {
    return ab.x*float3(0.015,0.85,0.72)+ab.y*float3(1,0.38,0.015);
}
kernel void blurInks(texture2d<float> source [[texture(0)]],texture2d<float,access::write> dest [[texture(1)]],
                     constant float2 &cfg [[buffer(0)]],uint2 p [[thread_position_in_grid]]) {
    constexpr sampler s(filter::linear,address::clamp_to_edge);
    float2 size=float2(dest.get_width(),dest.get_height());
    float2 axis=cfg.x==0 ? float2(1,0) : float2(0,1);
    float3 sum=0;
    for (int k=-3;k<=3;k++) {
        float3 c=source.sample(s,(float2(p)+0.5f+axis*float(k))/size).rgb;
        if (cfg.x==0) {
            c=inkLight(max(c.xy,0.f))*cfg.y;
            c*=smoothstep(0.35f,0.9f,max(c.x,max(c.y,c.z)));
        }
        int a=abs(k);
        sum+=c*float(a==0 ? 20 : a==1 ? 15 : a==2 ? 6 : 1);
    }
    dest.write(float4(sum/64,1),p);
}
fragment float4 inkDisplay(VertexOut in [[stage_in]],texture2d<float> dye [[texture(0)]],
                           texture2d<float> glow [[texture(1)]],constant float4 &settings [[buffer(0)]]) {
    constexpr sampler s(filter::nearest);
    float2 ab=max(0.f,dye.sample(s,in.textureCoorinates).xy);
    if (settings.x>0) {
        float v=settings.x==1 ? ab.x : ab.y;
        return float4(float3(saturate(v)),1);
    }
    constexpr sampler smooth(filter::linear,address::clamp_to_edge);
    float3 linear=inkLight(ab)*settings.y;
    if (settings.z>0) linear+=0.42f*glow.sample(smooth,in.textureCoorinates).rgb;
    return float4(pow(1-exp(-linear),float3(1.f/2.2f)),1);
}

// MARK: Fluid Lab probe

// GPU ABI: matches ProbeRequestData in ProbeSampler.swift.
struct ProbeRequestData { uint2 cell; uint slot; uint padding; };
// GPU ABI: matches ProbeRawSample in LabInspection.swift. Storage components:
// +x right, +y down; `top` is row − 1. Edge neighbours are clamped and rejected on the CPU.
struct ProbeResult {
    float2 centre; float2 left; float2 right; float2 top; float2 bottom;
    float curl; float speedMaximum; float curlExtent; uint valid;
    float2 nw, ne, sw, se;
    float2 pressureLR, pressureTB, pressureMean;
    float2 previous, transported, forced, confined, before;
};

// Reads cell centres exactly from the current velocity and the matching final curl.
kernel void sampleProbe(texture2d<float, access::read> velocity [[texture(0)]],
                        texture2d<float, access::read> curl [[texture(1)]],
                        texture2d<float, access::read> pressure [[texture(2)]],
                        texture2d<float, access::read> stages [[texture(3)]],
                        device const float4 &statistics [[buffer(0)]],
                        device ProbeResult *results [[buffer(1)]],
                        constant ProbeRequestData &request [[buffer(2)]],
                        uint gid [[thread_position_in_grid]]) {
    if (gid != 0) return;
    uint2 size(velocity.get_width(), velocity.get_height());
    uint2 c = min(request.cell, size - 1);
    ProbeResult result = {};
    if (all(c > 0u) && all(c + 1u < size)) {
        result.nw = velocity.read(c - 1u).xy;
        result.ne = velocity.read(uint2(c.x + 1, c.y - 1)).xy;
        result.sw = velocity.read(uint2(c.x - 1, c.y + 1)).xy;
        result.se = velocity.read(c + 1u).xy;
        result.pressureLR = float2(pressure.read(c - uint2(1,0)).x, pressure.read(c + uint2(1,0)).x);
        result.pressureTB = float2(pressure.read(c - uint2(0,1)).x, pressure.read(c + uint2(0,1)).x);
    }
    result.pressureMean = float2(pressure.read(c).x, statistics.x);
    if (request.padding != 0) {
        result.previous = stages.read(uint2(0,0)).xy;
        result.transported = stages.read(uint2(1,0)).xy;
        result.forced = stages.read(uint2(2,0)).xy;
        result.confined = stages.read(uint2(3,0)).xy;
        result.before = float2(stages.read(uint2(4,0)).x, 1);
    }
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

// MARK: - Fluid Lab release 2: material grid, paths and engraved flow

struct MaterialGridParams { float2 origin; float spacing; uint nodesPerSide; uint step; uint padding; };   // 24 bytes

kernel void resetMaterialGrid(device float4 *nodes [[buffer(0)]], constant MaterialGridParams &p [[buffer(1)]],
                              constant float2 &grid [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    if (i >= p.nodesPerSide * p.nodesPerSide) return;
    float2 position = p.origin + p.spacing * float2(i % p.nodesPerSide, i / p.nodesPerSide);
    nodes[i] = float4(position / grid, 0, 0);
}
// Same velocity sampling, direction and step displacement as advanceParticles. A node whose
// midpoint or endpoint would leave the particle bounds escapes: it is frozen, flagged and never
// recycled or reconnected.
kernel void advanceMaterialGrid(device float4 *nodes [[buffer(0)]], constant MaterialGridParams &p [[buffer(1)]],
                                texture2d<float> velocity [[texture(0)]], uint i [[thread_position_in_grid]]) {
    if (i >= p.nodesPerSide * p.nodesPerSide) return;
    float4 node = nodes[i];
    if (node.z != 0) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 grid(velocity.get_width(), velocity.get_height());
    float2 lower = min(float2(0.5), 1.5 / grid), upper = 1 - lower;
    // Textually the marker update, so non-escaped nodes match the markers bitwise; reaching a
    // clamp bound means the unclamped step would have left the marker region.
    float2 p0 = node.xy;
    float2 midpoint = clamp(p0 + 0.5 * velocity.sample(s, p0).xy / grid, lower, upper);
    float2 next = clamp(p0 + velocity.sample(s, midpoint).xy / grid, lower, upper);
    bool escaped = any(midpoint == lower) || any(midpoint == upper) || any(next == lower) || any(next == upper) || any(isnan(next));
    nodes[i] = escaped ? float4(node.xy, 1, float(p.step + 1)) : float4(next, 0, 0);
}

struct LineOut { float4 position [[position]]; float across; float alpha; float3 color; float dash; };
// Origin and spacing in grid units; grid = (width, height): x is normalized by the width, y by the height.
struct MaterialGridDraw { float2 pointSize; int2 selected; float2 origin; float2 grid; float spacing; uint nodesPerSide; };   // 40 bytes

inline float2 materialInitial(uint id, constant MaterialGridDraw &d) {
    return (d.origin + d.spacing * float2(id % d.nodesPerSide, id / d.nodesPerSide)) / d.grid;
}
inline LineOut lineVertex(float2 a, float2 b, float widthPoints, uint vid, float2 pointSize, float3 color, float alpha, float dash) {
    float2 delta = (b - a) * pointSize;
    float len = length(delta);
    float2 normal = len > 1e-6 ? float2(-delta.y, delta.x) / len : float2(0);
    float2 local = quadCorners[vid];
    float2 p = mix(a, b, (local.x + 1) * 0.5) + normal * local.y * widthPoints * 0.5 / pointSize;
    float2 xy = p * 2 - 1;
    return {float4(xy.x, -xy.y, 0, 1), local.y, len > 1e-6 ? alpha : 0.0f, color, dash};
}
// Instances: 1152 grid segments, 32 selected-cell segments, 256 starting-boundary segments and
// 32 selected starting-square segments.
vertex LineOut materialGridVertex(uint vid [[vertex_id]], uint instance [[instance_id]],
                                  device const float4 *nodes [[buffer(0)]], constant MaterialGridDraw &d [[buffer(1)]]) {
    uint n = d.nodesPerSide, segments = n - 1, lines = (n - 1) / 8 + 1;
    uint gridSegments = 2 * lines * segments;
    uint a, b; bool initial = false; float width = 1.4f; float3 color = float3(1); float alpha = 0.8f; float dash = 0;
    if (instance < gridSegments) {
        uint line = instance / segments, k = instance % segments;
        if (line < lines) { uint row = line * 8; a = row * n + k; b = a + 1; }
        else { uint column = (line - lines) * 8; a = k * n + column; b = a + n; }
    } else if (instance < gridSegments + 32 + 4 * segments + 32) {
        uint k = instance - gridSegments;
        bool selectedCurrent = k < 32;
        bool outerStart = !selectedCurrent && k < 32 + 4 * segments;
        if (!outerStart && d.selected.x < 0) return {float4(2, 2, 0, 1), 0, 0, float3(0), 0};
        uint left, top, side;
        if (outerStart) { k -= 32; left = 0; top = 0; side = segments; }
        else { if (!selectedCurrent) k -= 32 + 4 * segments; left = uint(d.selected.x) * 8; top = uint(d.selected.y) * 8; side = 8; }
        uint edge = k / side, j = k % side;
        uint2 p0, p1;
        if (edge == 0) { p0 = uint2(left, top + j); p1 = uint2(left, top + j + 1); }
        else if (edge == 1) { p0 = uint2(left + j, top + side); p1 = uint2(left + j + 1, top + side); }
        else if (edge == 2) { p0 = uint2(left + side, top + side - j); p1 = uint2(left + side, top + side - j - 1); }
        else { p0 = uint2(left + side - j, top); p1 = uint2(left + side - j - 1, top); }
        a = p0.y * n + p0.x; b = p1.y * n + p1.x;
        initial = !selectedCurrent;
        if (selectedCurrent) { width = 3.0f; color = float3(1.0, 0.86, 0.2); alpha = 1; }
        else if (outerStart) { width = 1.2f; alpha = 0.35f; dash = 1; }
        else { width = 1.6f; color = float3(1.0, 0.86, 0.2); alpha = 0.6f; dash = 1; }
    } else return {float4(2, 2, 0, 1), 0, 0, float3(0), 0};
    float2 pa = initial ? materialInitial(a, d) : nodes[a].xy, pb = initial ? materialInitial(b, d) : nodes[b].xy;
    if (!initial && (nodes[a].z != 0 || nodes[b].z != 0)) return {float4(2, 2, 0, 1), 0, 0, float3(0), 0};
    LineOut out = lineVertex(pa, pb, width, vid, d.pointSize, color, alpha, dash);
    out.dash = dash > 0 ? float((instance % 2)) : 0;
    return out;
}
fragment float4 lineFragment(LineOut in [[stage_in]]) {
    if (in.dash > 0.5f) discard_fragment();
    float edge = abs(in.across);
    float a = in.alpha * (1 - smoothstep(0.55f, 1.0f, edge));
    float3 color = mix(in.color, in.color * 0.25f, smoothstep(0.35f, 0.8f, edge));
    return float4(color, a);
}

struct SeedTracerState { float2 position; uint count; uint startStep; };
kernel void advanceStreak(device float2 *positions [[buffer(0)]], constant float2 &seed [[buffer(1)]],
                          constant uint &slot [[buffer(2)]], texture2d<float> velocity [[texture(0)]],
                          uint k [[thread_position_in_grid]]) {
    if (k == slot) { positions[k] = seed; return; }
    if (is_null_texture(velocity)) return;
    float2 p = positions[k];
    if (p.x < 0) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 grid(velocity.get_width(), velocity.get_height());
    float2 lo = min(float2(0.5), 1.5 / grid), hi = 1 - lo;
    float2 mid = clamp(p + 0.5 * velocity.sample(s, p).xy / grid, lo, hi);
    float2 q = p + velocity.sample(s, mid).xy / grid;
    positions[k] = all(q >= lo) && all(q <= hi) ? q : float2(-1);
}
kernel void resetSeedTracer(device SeedTracerState &tracer [[buffer(0)]], device float2 *history [[buffer(1)]],
                            constant float2 &seed [[buffer(2)]], constant uint &step [[buffer(3)]]) {
    tracer.position = seed; tracer.count = 1; tracer.startStep = step; history[0] = seed;
}
// The trail marker moves exactly like a passive particle (advanceParticles), one sample per step.
kernel void advanceSeedTracer(device SeedTracerState &tracer [[buffer(0)]], device float2 *history [[buffer(1)]],
                              constant uint &capacity [[buffer(2)]], texture2d<float> velocity [[texture(0)]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 grid(velocity.get_width(), velocity.get_height());
    float2 lower = min(float2(0.5), 1.5 / grid), upper = 1 - lower;
    float2 p = tracer.position;
    float2 midpoint = clamp(p + 0.5 * velocity.sample(s, p).xy / grid, lower, upper);
    p = clamp(p + velocity.sample(s, midpoint).xy / grid, lower, upper);
    tracer.position = p; history[tracer.count % capacity] = p; tracer.count += 1;
}

// Frozen streamline through the seed: midpoint steps of `step` cells along u/|u|. Thread 0 traces
// forward into points[512 + k], thread 1 backward into points[512 - k]. info[t] = (count, reason).
kernel void traceStreamline(texture2d<float> velocity [[texture(0)]], constant float2 &seed [[buffer(0)]],
                            device float2 *points [[buffer(1)]], device uint2 *info [[buffer(2)]],
                            constant float3 &limits [[buffer(3)]], uint t [[thread_position_in_grid]]) {
    if (t > 1) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 grid(velocity.get_width(), velocity.get_height());
    float h = limits.x, eps = limits.z, direction = t == 0 ? 1.0f : -1.0f;
    uint maximum = uint(limits.y);
    float2 x = seed * grid;
    if (t == 0) points[maximum] = seed;
    uint count = 0, reason = 3;
    for (uint k = 0; k < maximum; k++) {
        float2 v = velocity.sample(s, x / grid).xy;
        if (length(v) < eps) { reason = 2; break; }
        float2 midpoint = x + 0.5f * h * direction * normalize(v);
        float2 vm = velocity.sample(s, midpoint / grid).xy;
        if (length(vm) < eps) { reason = 2; break; }
        float2 next = x + h * direction * normalize(vm);
        if (any(next < 0.5f) || any(next > grid - 0.5f) || any(isnan(next))) { reason = 1; break; }
        x = next; count++;
        points[t == 0 ? maximum + count : maximum - count] = x / grid;
    }
    info[t] = uint2(count, reason);
}
struct FlowLineDraw { float2 pointSize; uint maximum; uint capacity; uint streamline; uint trail; };
// Instances: 2 × maximum streamline segments, then capacity − 1 trail segments.
vertex LineOut flowLineVertex(uint vid [[vertex_id]], uint instance [[instance_id]],
                              device const float2 *points [[buffer(0)]], device const uint2 *info [[buffer(1)]],
                              device const SeedTracerState &tracer [[buffer(2)]], device const float2 *history [[buffer(3)]],
                              constant FlowLineDraw &d [[buffer(4)]], device const float2 *streak [[buffer(5)]],
                              constant uint2 &order [[buffer(6)]]) {
    LineOut hidden = {float4(2, 2, 0, 1), 0, 0, float3(0), 0};
    uint m = d.maximum;
    if (instance < 2 * m) {
        if (d.streamline == 0) return hidden;
        uint first = m - info[1].x, last = m + info[0].x;
        if (instance < first || instance + 1 > last) return hidden;
        LineOut out = lineVertex(points[instance], points[instance + 1], 2.0f, vid, d.pointSize, float3(0.75, 0.97, 1.0), 0.95f, 0);
        out.dash = (instance / 5) % 2 == 1 ? 1 : 0;
        return out;
    }
    uint k = instance - 2 * m;
    if (k < d.capacity - 1) {
        uint count = min(tracer.count, d.capacity);
        if (d.trail == 0 || k + 1 >= count) return hidden;
        uint oldest = tracer.count > d.capacity ? tracer.count % d.capacity : 0;
        return lineVertex(history[(oldest + k) % d.capacity], history[(oldest + k + 1) % d.capacity], 2.6f, vid, d.pointSize,
                          float3(1.0, 0.66, 0.16), 1.0f, 0);
    }
    k -= d.capacity - 1;
    if (k + 1 >= order.y) return hidden;
    float2 a = streak[(order.x + k) % 1024], b = streak[(order.x + k + 1) % 1024];
    if (a.x < 0 || b.x < 0) return hidden;
    // A centred dot along each adjacent pair. Thin dense releases by age for visible gaps.
    float len = length((b-a)*d.pointSize);
    if (len < 1e-5f || (order.y-2-k) % uint(clamp(ceil(5.0f/len),1.0f,1024.0f)) != 0) return hidden;
    float2 halfDot = (b-a) * (1.5f/len), mid = (a+b)*0.5f;
    return lineVertex(mid-halfDot, mid+halfDot, 4, vid, d.pointSize, float3(1,0.36,0.88), 1, 0);
}
// Seed marker drawn by the probe glyph pipeline (kind 3 ring) to avoid another pass.

struct LICParams { float2 outputSize; uint halfLength; float step; float negligible; };
inline float licNoise(float2 x) {
    uint2 c = uint2(int2(floor(x * 2.0f)) + 4096);
    uint h = c.x * 73856093u ^ c.y * 19349663u;
    h ^= h >> 13; h *= 0x5bd1e995u; h ^= h >> 15;
    return float(h & 0xffffu) / 65535.0f;
}
kernel void transportNoise(texture2d<float> velocity [[texture(0)]],texture2d<float> old [[texture(1)]],
                           texture2d<float,access::write> dest [[texture(2)]],constant uint2 &flags [[buffer(0)]],
                           uint2 p [[thread_position_in_grid]]) {
    constexpr sampler s(filter::linear,address::clamp_to_edge);
    float2 uv=(float2(p)+0.5f)/float2(dest.get_width(),dest.get_height());
    float2 back=uv-velocity.sample(s,uv).xy/float2(velocity.get_width(),velocity.get_height());
    float seed=licNoise(float2(p)+float2(flags.x%4096,(flags.x*31)%4096));
    float value=seed;
    if (!flags.y && all(back>=0) && all(back<=1)) {
        float prior=old.sample(s,back).x;
        value=mix(prior,seed,0.08f);
    }
    dest.write(float4(value),p);
}
kernel void movingLIC(texture2d<float> velocity [[texture(0)]],texture2d<float> noise [[texture(1)]],
                      texture2d<float,access::write> dest [[texture(2)]],uint2 p [[thread_position_in_grid]]) {
    constexpr sampler s(filter::linear,address::clamp_to_edge);
    float2 size=float2(dest.get_width(),dest.get_height()),uv=(float2(p)+0.5f)/size;
    float2 ratio=size/float2(velocity.get_width(),velocity.get_height());
    float sum=noise.read(p).x, count=1;
    for (int sign=-1;sign<=1;sign+=2) {
        float2 q=uv;
        for (int i=0;i<3;i++) {
            float2 v=velocity.sample(s,q).xy*ratio;
            if (dot(v,v)<1e-10f) break;
            q+=float(sign)*normalize(v)/size;
            if (any(q<0) || any(q>1)) break;
            sum+=noise.sample(s,q).x; count+=1;
        }
    }
    dest.write(float4(sum/count),p);
}

// Deterministic noise line integral convolution with a bounded symmetric box kernel along the
// frozen velocity direction. Presentation only.
kernel void computeLIC(texture2d<float> velocity [[texture(0)]], texture2d<float, access::write> output [[texture(1)]],
                       constant LICParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(p.outputSize.x) || gid.y >= uint(p.outputSize.y)) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 grid(velocity.get_width(), velocity.get_height());
    float2 x0 = (float2(gid) + 0.5f) / p.outputSize * grid;
    float sum = licNoise(x0), count = 1;
    for (int direction = -1; direction <= 1; direction += 2) {
        float2 x = x0;
        for (uint k = 0; k < p.halfLength; k++) {
            float2 v = velocity.sample(s, x / grid).xy;
            if (length(v) < p.negligible) break;
            float2 midpoint = x + 0.5f * p.step * float(direction) * normalize(v);
            float2 vm = velocity.sample(s, midpoint / grid).xy;
            if (length(vm) < p.negligible) break;
            x += p.step * float(direction) * normalize(vm);
            if (any(x < 0) || any(x > grid)) break;
            sum += licNoise(x); count += 1;
        }
    }
    output.write(float4(sum / count, 0, 0, 1), gid);
}

// MARK: - Fluid Lab release 3: circulation

struct LoopRequest { float2 centre; float radius; uint samples; uint coverage; uint padding0; uint padding1; uint padding2; };
inline float2 bilinearVelocity(texture2d<float> velocity, float2 x) {
    int2 size = int2(velocity.get_width(), velocity.get_height());
    float2 f = x - 0.5f;
    int2 i0 = int2(floor(f));
    float2 t = f - float2(i0);
    auto texel = [&](int2 c) { return velocity.read(uint2(clamp(c, int2(0), size - 1))).xy; };
    float2 v = mix(mix(texel(i0), texel(i0 + int2(1, 0)), t.x), mix(texel(i0 + int2(0, 1)), texel(i0 + int2(1, 1)), t.x), t.y);
    return float2(v.x, -v.y);                            // mathematical components, y up
}
// Even/odd ray test; horizontal edges never divide by zero. For whole-cell
// classification reject subcell work only if no segment can touch the square.
inline bool polygonInside(constant float2 *p, uint n, float2 q, bool classify, thread bool &boundary) {
    bool inside = false;
    float2 a = p[n-1];
    for (uint i = 0; i < n; i++) {
        float2 b = p[i], e = b-a;
        if ((a.y > q.y) != (b.y > q.y) && q.x < a.x + (q.y-a.y)*e.x/e.y) inside = !inside;
        if (classify && all(max(a,b) >= q-0.5f) && all(min(a,b) <= q+0.5f) &&
            abs(dot(float2(e.y,-e.x),q-a)) <= 0.501f*(abs(e.x)+abs(e.y))) boundary = true;
        a = b;
    }
    return inside;
}
kernel void measurePolygon(texture2d<float> velocity [[texture(0)]], texture2d<float> curl [[texture(1)]],
                           constant float2 *p [[buffer(0)]], device float4 *results [[buffer(1)]],
                           constant uint4 &box [[buffer(2)]], constant uint4 &params [[buffer(3)]],
                           device const float4 &stats [[buffer(4)]],
                           uint tid [[thread_index_in_threadgroup]], uint group [[threadgroup_position_in_grid]]) {
    threadgroup float4 sums[256];
    uint n=params.x, s=params.y, base=params.z, groups=params.w;
    // A rectangular selection factors into independent 1D coverage counts.
    // Use the same half-open subcell tests as the general ray crossings.
    bool rectangle=n==4 && ((p[0].x==p[1].x && p[1].y==p[2].y && p[2].x==p[3].x && p[3].y==p[0].y)
                       || (p[0].y==p[1].y && p[1].x==p[2].x && p[2].y==p[3].y && p[3].x==p[0].x));
    uint id = group*256+tid;
    float line=0, area=0, covered=0;
    // One SIMD group per edge; distribute midpoint samples across its lanes.
    uint edge=id/32;
    if (edge < n) {
        float2 a=p[edge], d=p[(edge+1)%n]-a;
        uint panels=max(1u,uint(ceil(length(d)*float(s)*0.25f)));
        float2 delta=d/float(panels);
        for (uint j=id%32; j<panels; j+=32)
            line += dot(bilinearVelocity(velocity,a+(float(j)+0.5f)*delta),float2(delta.x,-delta.y));
    }
    for (uint k=id; k<box.z*box.w; k+=groups*256) {
        uint2 cell=box.xy+uint2(k%box.z,k/box.z);
        if (rectangle) {
            float2 lo=min(p[0],p[2]), hi=max(p[0],p[2]);
            uint2 hits=uint2(s);
            if (any(float2(cell)<lo) || any(float2(cell+1)>hi)) {
                hits=0;
                for (uint j=0;j<s;j++) {
                    float2 q=float2(cell)+(float(j)+0.5f)/float(s);
                    hits+=select(uint2(0),uint2(1),(q>=lo)&(q<hi));
                }
            }
            float weight=float(hits.x*hits.y)/float(s*s);
            area-=curl.read(cell).x*weight;
            covered+=weight;
            continue;
        }
        bool boundary=false;
        float coverage=polygonInside(p,n,float2(cell)+0.5f,true,boundary) ? 1 : 0;
        if (boundary) {
            uint hits=0;
            for (uint j=0; j<s*s; j++) {
                float2 q=float2(cell)+(float2(j%s,j/s)+0.5f)/float(s);
                hits += polygonInside(p,n,q,false,boundary) ? 1 : 0;
            }
            coverage=float(hits)/float(s*s);
        }
        area -= curl.read(cell).x*coverage;
        covered += coverage;
    }
    sums[tid]=float4(line,area,covered,0);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride=128; stride; stride/=2) {
        if (tid<stride) sums[tid]+=sums[tid+stride];
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (!tid) results[base+group]=float4(sums[0].xyz,stats.z);
}
vertex LineOut polygonVertex(uint vid [[vertex_id]], uint i [[instance_id]],
                             constant float2 *p [[buffer(0)]], constant uint4 &params [[buffer(1)]],
                             constant float2 &size [[buffer(2)]]) {
    uint n=params.x;
    if (i<n) {
        bool selected= i==params.z;
        float2 h=float2(selected ? 5.0f : 3.0f,0)/size;
        return lineVertex(p[i]-h,p[i]+h,selected ? 10 : 6,vid,size,selected ? float3(1,0.5,0) : float3(1),1,0);
    }
    i-=n;
    return lineVertex(p[i],p[(i+1)%n],2.5f,vid,size,float3(0.4,1,0.85),1,0);
}

// One threadgroup per loop. results[slot * 2 + group] = (∮ u·dl, ∬ ω dA, covered area, curl extent).
// Both use Float32 accumulation and the same snapshot; neither is derived from the other.
kernel void measureCirculation(texture2d<float> velocity [[texture(0)]], texture2d<float> curl [[texture(1)]],
                               constant LoopRequest *loops [[buffer(0)]], device float4 *results [[buffer(1)]],
                               constant uint &resultOffset [[buffer(2)]], device const float4 &stats [[buffer(3)]],
                               uint tid [[thread_index_in_threadgroup]], uint group [[threadgroup_position_in_grid]],
                               uint threads [[threads_per_threadgroup]]) {
    threadgroup float lineSums[256], areaSums[256], coverSums[256];
    LoopRequest loop = loops[group];
    float r = loop.radius;
    float line = 0;
    for (uint k = tid; k < loop.samples; k += threads) {
        float theta = (float(k) + 0.5f) / float(loop.samples) * 2 * M_PI_F;
        float c = cos(theta), s = sin(theta);
        float2 x = float2(loop.centre.x + r * c, loop.centre.y - r * s);   // y-down point, anticlockwise in y up
        float2 u = bilinearVelocity(velocity, x);
        line += dot(u, float2(-s, c)) * r * 2 * M_PI_F / float(loop.samples);
    }
    int x0 = int(floor(loop.centre.x - r)) - 1, x1 = int(ceil(loop.centre.x + r)) + 1;
    int y0 = int(floor(loop.centre.y - r)) - 1, y1 = int(ceil(loop.centre.y + r)) + 1;
    uint width = uint(x1 - x0 + 1), total = width * uint(y1 - y0 + 1);
    float area = 0, covered = 0, r2 = r * r;
    uint S = loop.coverage;
    for (uint k = tid; k < total; k += threads) {
        int2 cell = int2(x0 + int(k % width), y0 + int(k / width));
        float2 lo = float2(cell), hi = lo + 1;
        float2 nearest = clamp(loop.centre, lo, hi);
        float2 far = max(abs(loop.centre - lo), abs(loop.centre - hi));
        float coverage;
        if (dot(far, far) <= r2) coverage = 1;
        else if (distance_squared(nearest, loop.centre) >= r2) coverage = 0;
        else {
            uint inside = 0;
            for (uint j = 0; j < S * S; j++) {
                float2 q = lo + (float2(j % S, j / S) + 0.5f) / float(S);
                inside += distance_squared(q, loop.centre) < r2 ? 1 : 0;
            }
            coverage = float(inside) / float(S * S);
        }
        if (coverage > 0) {
            area += -curl.read(uint2(cell)).x * coverage;   // mathematical curl, y up
            covered += coverage;
        }
    }
    lineSums[tid] = line; areaSums[tid] = area; coverSums[tid] = covered;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = threads / 2; stride > 0; stride /= 2) {
        if (tid < stride) { lineSums[tid] += lineSums[tid + stride]; areaSums[tid] += areaSums[tid + stride]; coverSums[tid] += coverSums[tid + stride]; }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0) results[resultOffset + group] = float4(lineSums[0], areaSums[0], coverSums[0], stats.z);
}

struct LoopGlyphDraw { float2 pointSize; float2 centre; float radius; uint valid; uint handles; uint padding; };
struct LoopOut { float4 position [[position]]; float2 local; };
// local is in view points relative to the loop centre (y down).
vertex LoopOut loopGlyphVertex(uint vid [[vertex_id]], constant LoopGlyphDraw &d [[buffer(0)]]) {
    float extent = d.radius * d.pointSize.x + 20;
    float2 local = quadCorners[vid] * extent;
    float2 p = d.centre + local / d.pointSize;
    float2 xy = p * 2 - 1;
    return {float4(xy.x, -xy.y, 0, 1), local};
}
fragment float4 loopGlyphFragment(LoopOut in [[stage_in]], constant LoopGlyphDraw &d [[buffer(0)]]) {
    float R = d.radius * d.pointSize.x, rho = length(in.local);
    float4 color = float4(0);
    if (d.valid != 0 && rho < R) color = float4(1, 1, 1, 0.10);
    float ring = abs(rho - R);
    bool gap = false;
    if (d.valid == 0 && ring < 2.6f) {
        float angle = atan2(-in.local.y, in.local.x);           // y up, anticlockwise positive
        gap = fmod(floor((angle + M_PI_F) * R / 6.0f), 2.0f) == 0;
    }
    if (ring < 2.6f && !gap) {
        float3 c = d.valid != 0 ? float3(1) : float3(1, 0.3, 0.25);
        float a = 1 - smoothstep(1.4f, 2.6f, ring);
        color = mix(color, float4(mix(c, float3(0.05), smoothstep(0.9f, 1.8f, ring)), 1), a);
    }
    // Eight anticlockwise chevrons on the ring.
    if (d.valid != 0 && ring < 12.0f) {                        // every chevron pixel lies within 11.7 px of the ring
        for (int k = 0; k < 8; k++) {
            float a0 = (float(k) + 0.5f) * M_PI_F / 4;
            float2 at = float2(cos(a0), -sin(a0)) * R, tangent = float2(-sin(a0), -cos(a0));
            float2 q = in.local - at;
            float along = dot(q, tangent), across = dot(q, float2(-tangent.y, tangent.x));
            // Dark ink with a white halo: readable on dark dye and on the light curl palette.
            float chevron = abs(abs(across) - (7.0f - along));
            if (along > -4 && along < 7.5f && abs(across) < 9.0f && chevron < 3.0f)
                color = float4(chevron < 1.6f ? float3(0.05) : float3(1), 1);
        }
    }
    if (d.handles != 0) {
        float centreHandle = length(in.local), radiusHandle = length(in.local - float2(R, 0));
        for (float h : {centreHandle, radiusHandle}) {
            if (h < 6.5f) color = float4(h < 4.5f ? float3(1.0, 0.86, 0.2) : float3(0.05), 1);
        }
    }
    return color;
}

// Fluid Lab D2: one-threadgroup reductions over a captured projection field. Observation only.
// mode 0: value.x; 1: |value.xy|; 2: divergence of a velocity with the production central
// difference and edge clamp, 0.5(u[i+1] − u[i−1] + v[j+1] − v[j−1]); 3: Poisson residual
// b − (p[i−1] + p[i+1] + p[j−1] + p[j+1] − 4p), the production compact Laplacian with edge clamp
// (texture 0 is p, texture 1 is b). Writes (sum, sum of squares, min, max) for every cell, then
// for the cells at least two from the edge. Dispatch exactly one threadgroup of 256 threads.
kernel void projectionStatistics(texture2d<float, access::read> a [[texture(0)]],
                                 texture2d<float, access::read> b [[texture(1)]],
                                 constant uint &mode [[buffer(0)]], device float4 *out [[buffer(1)]],
                                 uint tid [[thread_index_in_threadgroup]]) {
    int w = int(a.get_width()), h = int(a.get_height());
    auto at = [&](int x, int y) { return a.read(uint2(clamp(x, 0, w - 1), clamp(y, 0, h - 1))); };
    float4 all = float4(0, 0, INFINITY, -INFINITY), inner = all;
    for (int i = int(tid); i < w * h; i += 256) {
        int x = i % w, y = i / w;
        float v;
        if (mode == 0) v = at(x, y).x;
        else if (mode == 1) v = length(at(x, y).xy);
        else if (mode == 2) v = 0.5f * (at(x + 1, y).x - at(x - 1, y).x + at(x, y + 1).y - at(x, y - 1).y);
        else v = b.read(uint2(x, y)).x - (at(x - 1, y).x + at(x + 1, y).x + at(x, y - 1).x + at(x, y + 1).x - 4 * at(x, y).x);
        all = float4(all.x + v, all.y + v * v, min(all.z, v), max(all.w, v));
        if (x >= 2 && y >= 2 && x < w - 2 && y < h - 2) inner = float4(inner.x + v, inner.y + v * v, min(inner.z, v), max(inner.w, v));
    }
    threadgroup float4 sums[256], inners[256];
    sums[tid] = all; inners[tid] = inner;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 128; stride > 0; stride >>= 1) {
        if (tid < stride) {
            float4 p = sums[tid], q = sums[tid + stride];
            sums[tid] = float4(p.x + q.x, p.y + q.y, min(p.z, q.z), max(p.w, q.w));
            p = inners[tid]; q = inners[tid + stride];
            inners[tid] = float4(p.x + q.x, p.y + q.y, min(p.z, q.z), max(p.w, q.w));
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0) { out[0] = sums[0]; out[1] = inners[0]; }
}

// Fluid Lab E2: shared display ranges for runs A and B, 256 bytes apart: out[0] A (own pressure mean; the larger
// speed, curl and pressure extents of the two runs), out[16] B, out[32] A − B (mean difference; extent for this
// field; dye ±1).
kernel void combineComparisonStatistics(device const float4 *a [[buffer(0)]], device const float4 *b [[buffer(1)]],
                                        device float4 *out [[buffer(2)]], constant uint &field [[buffer(3)]]) {
    float speed = max(a[0].y, b[0].y), curl = max(a[0].z, b[0].z), pressure = max(a[0].w, b[0].w);
    out[0] = float4(a[0].x, speed, curl, pressure);
    out[16] = float4(b[0].x, speed, curl, pressure);
    float extent = field == 3 ? curl : (field == 1 ? pressure : (field == 0 ? 1.0f : speed));
    // .x: mean(A pressure) − mean(B pressure), computed once so equal runs subtract an exact zero.
    out[32] = float4(a[0].x - b[0].x, speed, extent, extent);
}

// Fluid Lab E2: A − B with matched coordinates. Velocity keeps both components; pressure is taken relative to each
// run's own mean (the gauge is not fixed); dye and curl are plain differences.
fragment half2 comparisonDifference(VertexOut in [[stage_in]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]],
                                    device const float4 *stats [[buffer(0)]], constant uint &field [[buffer(1)]]) {
    // IEEE arithmetic here: with single-precision pressure, fast-math reassociation of (a − b) − m would make
    // the swapped run (b − a) + m differ from the exact negation in the last bit.
#pragma METAL fp math_mode(safe)
    constexpr sampler s(filter::nearest);
    float2 va = a.sample(s, in.textureCoorinates).xy, vb = b.sample(s, in.textureCoorinates).xy;
    if (field == 2) return half2(va - vb);
    // (a − b) − (mean a − mean b), the mean difference precomputed in stats[32].x.
    if (field == 1) return half2((va.x - vb.x) - stats[32].x, 0);
    return half2(va.x - vb.x, 0);
}
