#include <metal_stdlib>
using namespace metal;

// Fluid Lab F2–F4: physical 2D solver on a staggered (MAC) grid. Contract: docs/physical-2d-contract.md.
// u(i, j) at (iΔx, (j+½)Δy), stride nx+1, ny rows; v(i, j) at ((i+½)Δx, jΔy), stride nx, ny+1 rows;
// cells stride nx. Mathematical axes (y up). All kernels return early once `halted` is set.

// GPU ABI: matches PhysicalParams in PhysicalFluid2D.swift (offsets in bytes in comments).
struct PhysicalParams {
    int nx, ny, bcx, bcy;                         // 0: bcx 0 periodic, 1 inlet/outlet, 2 walls; bcy 0 periodic, 1 walls
    float dx, dy, nu, gx;                         // 16
    float dt, time, endTime, courant;             // 32
    float diffusion, inletMean, tolerance, rate;  // 48
    float initialDt, fluidCount, previousDt, lid; // 64: upper-wall tangential speed at offset 76
    uint halted, haltReason, probeU, probeV;      // 80: haltReason 1 non-finite rate, 2 Δt collapse
    uint step, singular, maxIterations, finished; // 96: finished once t reaches endTime (all work stops)
    int edge; float referenceSpeed, flux, absoluteFlux; // 112: prescribed x=3 and y=2
};

struct StageWeights { float base, current, inputOffset, outputOffset; };

inline float2 edgeValue(PhysicalParams P,float2 p,float t) {
    if (P.edge==3) {
        float2 q=p-4.f;
        float r2=dot(q,q);
        // Edge samples have r² ≥ 16, so subtraction is well conditioned.
        return r2==0 ? float2(0) : float2(-q.y,q.x)*((1-exp(-r2/(4*P.nu*(1+t))))/(2*M_PI_F*r2));
    }
    if (P.edge==1) return float2(0.5f+t,-0.25f+2*t);
    return float2(p.x==0 ? 1.f : 0.f,0); // intentionally incompatible test datum
}

struct CGState {
    float rz, rr;                                 // 0
    uint iterations, solves, unconverged, totalIterations, peak; // 20: iterations of the last solve; peak = most any used
};

// Per-step record, 16 floats. GPU ABI: matches PhysicalRecord in PhysicalFluid2D.swift.
struct PhysicalRecord {
    float time, dt, energy, rate;
    float divergenceRMS, divergenceMax, inletFlux, outletFlux;
    float probeU, probeV, iterations, unconverged;
    float advectiveNumber, diffusionNumber, maxSpeed, step;
};


// MARK: indexing and boundary values

struct Grid {
    PhysicalParams P;
    device const uchar *solid;
    int nx() const { return P.nx; }
    int ny() const { return P.ny; }
    int wrapX(int i) const { return (i % P.nx + P.nx) % P.nx; }
    int wrapY(int j) const { return (j % P.ny + P.ny) % P.ny; }
    bool isSolid(int i, int j) const {
        if (P.bcx == 0) i = wrapX(i); else if (i < 0 || i >= P.nx) return P.bcx==2;
        if (P.bcy == 0) j = wrapY(j); else if (j < 0 || j >= P.ny) return P.bcy==1;
        return solid[j * P.nx + i] != 0;
    }
    // u-face (i, j) is blocked when an adjacent cell is solid.
    bool uBlocked(int i, int j) const { return isSolid(i - 1, j) || isSolid(i, j); }
    bool vBlocked(int i, int j) const {
        if (P.bcy == 1 && (j <= 0 || j >= P.ny)) return true;                         // wall faces
        return isSolid(i, j - 1) || isSolid(i, j);
    }
    float inlet(int j) const {
        float y = (float(j) + 0.5f) * P.dy, h = float(P.ny) * P.dy;
        return 6.0f * P.inletMean * y * (h - y) / (h * h);
    }
    // u at any integer (i, j), applying periodic wrap or the boundary ghosts of the contract.
    // No recursion (Metal does not support it): ghosts resolve to a sign and an interior index.
    float U(device const float *u, int i, int j) const {
        if (P.bcy==2) {
            int x=clamp(i,0,P.nx);
            float a=u[clamp(j,0,P.ny-1)*(P.nx+1)+x];
            if (j<0 || j>=P.ny) return 2*edgeValue(P,float2(x*P.dx,j<0 ? 0.f : P.ny*P.dy),P.time).x-a;
            return a;
        }
        float sign = 1.0f;
        bool top = P.bcy == 1 && j >= P.ny;
        if (P.bcy == 0) j = wrapY(j);
        else if (j < 0) { sign = -1.0f; j = 0; }                                       // no-slip: ghost u = −u
        else if (j >= P.ny) { sign = -1.0f; j = P.ny - 1; }
        if (P.bcx == 0) i = wrapX(i);
        else if (P.bcx == 2 && (i<=0 || i>=P.nx)) return 0; // corners are side-normal faces
        else if (i <= 0) return sign * inlet(j);                                       // inlet face and beyond
        else if (i > P.nx) i = P.nx;                                                   // outlet zero gradient
        if (uBlocked(i, j)) return 0.0f;
        float value = sign * u[j * (P.nx + 1) + i];
        return top ? 2*P.lid+value : value;
    }
    float V(device const float *v, int i, int j) const {
        if (P.bcx==3) {
            int y=clamp(j,0,P.ny);
            float b=v[y*P.nx+clamp(i,0,P.nx-1)];
            if (i<0 || i>=P.nx) return 2*edgeValue(P,float2(i<0 ? 0.f : P.nx*P.dx,y*P.dy),P.time).y-b;
            return b;
        }
        float sign = 1.0f;
        if (P.bcx == 0) i = wrapX(i);
        else if (i < 0) { sign = -1.0f; i = 0; }                                       // inlet: v = 0 at x = 0
        else if (i >= P.nx) { if (P.bcx==2) sign=-1; i = P.nx - 1; }
        if (P.bcy == 0) j = wrapY(j);
        else if (j < 0 || j > P.ny) return 0.0f;
        if (vBlocked(i, j)) return 0.0f;
        return sign * v[j * P.nx + i];
    }
};

// MARK: momentum stages

kernel void physicalStageU(constant PhysicalParams &P [[buffer(0)]], constant StageWeights &W [[buffer(1)]],
                           device const float *u0 [[buffer(2)]], device const float *u [[buffer(3)]],
                           device const float *v [[buffer(4)]], device const uchar *solid [[buffer(5)]],
                           device float *out [[buffer(6)]], uint id [[thread_position_in_grid]]) {
    if (P.halted || P.finished) return;
    int stride = P.nx + 1;
    if (id >= uint(stride * P.ny)) return;
    if (W.current==0) { out[id]=u0[id]; return; }
    int i = int(id) % stride, j = int(id) / stride;
    Grid g{P, solid};
    g.P.time += W.inputOffset*P.dt;
    if (P.bcx==3 && (i==0 || i==P.nx)) {
        out[id]=edgeValue(P,float2(i*P.dx,(j+0.5f)*P.dy),P.time+W.outputOffset*P.dt).x; return;
    }
    if ((P.bcx == 0 && i == P.nx) || g.uBlocked(i, j)) { out[id] = 0.0f; return; }
    if (P.bcx == 1 && i == 0) { out[id] = g.inlet(j); return; }
    float c = g.U(u, i, j);
    float ue = 0.5f * (c + g.U(u, i + 1, j)), uw = 0.5f * (g.U(u, i - 1, j) + c);
    float un = 0.5f * (c + g.U(u, i, j + 1)), us = 0.5f * (g.U(u, i, j - 1) + c);
    float vn = 0.5f * (g.V(v, i - 1, j + 1) + g.V(v, i, j + 1)), vs = 0.5f * (g.V(v, i - 1, j) + g.V(v, i, j));
    float adv = (ue * ue - uw * uw) / P.dx + (vn * un - vs * us) / P.dy;
    float lap = (g.U(u, i + 1, j) - 2.0f * c + g.U(u, i - 1, j)) / (P.dx * P.dx)
              + (g.U(u, i, j + 1) - 2.0f * c + g.U(u, i, j - 1)) / (P.dy * P.dy);
    float advanced = c + P.dt * (-adv + P.nu * lap + P.gx);
    out[id] = W.base * u0[id] + W.current * advanced;
}

kernel void physicalStageV(constant PhysicalParams &P [[buffer(0)]], constant StageWeights &W [[buffer(1)]],
                           device const float *v0 [[buffer(2)]], device const float *u [[buffer(3)]],
                           device const float *v [[buffer(4)]], device const uchar *solid [[buffer(5)]],
                           device float *out [[buffer(6)]], uint id [[thread_position_in_grid]]) {
    if (P.halted || P.finished) return;
    if (id >= uint(P.nx * (P.ny + 1))) return;
    if (W.current==0) { out[id]=v0[id]; return; }
    int i = int(id) % P.nx, j = int(id) / P.nx;
    Grid g{P, solid};
    g.P.time += W.inputOffset*P.dt;
    if (P.bcy==2 && (j==0 || j==P.ny)) {
        out[id]=edgeValue(P,float2((i+0.5f)*P.dx,j*P.dy),P.time+W.outputOffset*P.dt).y; return;
    }
    if ((P.bcy == 0 && j == P.ny) || g.vBlocked(i, j)) { out[id] = 0.0f; return; }
    float c = g.V(v, i, j);
    float vn = 0.5f * (c + g.V(v, i, j + 1)), vs = 0.5f * (g.V(v, i, j - 1) + c);
    float ve = 0.5f * (c + g.V(v, i + 1, j)), vw = 0.5f * (g.V(v, i - 1, j) + c);
    float ue = 0.5f * (g.U(u, i + 1, j - 1) + g.U(u, i + 1, j)), uw = 0.5f * (g.U(u, i, j - 1) + g.U(u, i, j));
    float adv = (ue * ve - uw * vw) / P.dx + (vn * vn - vs * vs) / P.dy;
    float lap = (g.V(v, i + 1, j) - 2.0f * c + g.V(v, i - 1, j)) / (P.dx * P.dx)
              + (g.V(v, i, j + 1) - 2.0f * c + g.V(v, i, j - 1)) / (P.dy * P.dy);
    float advanced = c + P.dt * (-adv + P.nu * lap);
    out[id] = W.base * v0[id] + W.current * advanced;
}

// MARK: projection

// Optional diagnostic copy, encoded by the integration harness before the
// next stage can reuse its input. Never reimpose a boundary during capture.
kernel void physicalSnapshot(device const float *src [[buffer(0)]],device float *dst [[buffer(1)]],
                             uint i [[thread_position_in_grid]]) { dst[i]=src[i]; }

kernel void physicalGhosts(constant PhysicalParams &P [[buffer(0)]],device const uchar *mask [[buffer(1)]],
                           device const float *u [[buffer(2)]],device const float *v [[buffer(3)]],
                           device float4 *out [[buffer(4)]],uint i [[thread_position_in_grid]]) {
    Grid g{P,mask};
    out[i]=float4(g.U(u,i,-1),g.U(u,i,P.ny),g.V(v,-1,i),g.V(v,P.nx,i));
}

// Pressure-operator coefficients of cell (i, j): for each face, 1 when the neighbour couples (open face),
// 2 for the Dirichlet outlet ghost (handled separately), 0 when closed.
struct Coupling { float west, east, south, north, outlet; };
static Coupling coupling(Grid g, int i, int j) {
    PhysicalParams P = g.P;
    Coupling k{0, 0, 0, 0, 0};
    bool westBoundary = P.bcx != 0 && i == 0, eastBoundary = P.bcx != 0 && i == P.nx - 1;
    k.west = (!westBoundary && !g.isSolid(i - 1, j)) ? 1.0f : 0.0f;                    // inlet: Neumann
    if (eastBoundary) k.outlet = P.bcx==1 ? 1.0f : 0.f; else k.east = g.isSolid(i + 1, j) ? 0.0f : 1.0f;
    k.south = (P.bcy != 0 && j == 0) || g.isSolid(i, j - 1) ? 0.0f : 1.0f;
    k.north = (P.bcy != 0 && j == P.ny - 1) || g.isSolid(i, j + 1) ? 0.0f : 1.0f;
    return k;
}
// rhs = −D ũ on fluid cells (so K φ = rhs gives D(ũ − Gφ) = 0). Also rescales the stage's warm start.
kernel void physicalDivergence(constant PhysicalParams &P [[buffer(0)]], device const float *u [[buffer(1)]],
                               device const float *v [[buffer(2)]], device const uchar *solid [[buffer(3)]],
                               device float *rhs [[buffer(4)]], device float *phi [[buffer(5)]],
                               uint id [[thread_position_in_grid]]) {
    if (P.halted || P.finished || id >= uint(P.nx * P.ny)) return;
    int i = int(id) % P.nx, j = int(id) / P.nx;
    Grid g{P, solid};
    // Warm start: φ = Δt p, so the stage's last solution is rescaled when Δt changes (the last, shortened step).
    if (P.previousDt > 0 && P.dt > 0) phi[id] *= P.dt / P.previousDt;
    if (solid[id]) { rhs[id] = 0.0f; return; }
    float d = (g.U(u, i + 1, j) - g.U(u, i, j)) / P.dx + (g.V(v, i, j + 1) - g.V(v, i, j)) / P.dy;
    rhs[id] = -d;
}

constant uint kSolveThreads = 1024;

kernel void physicalCheckFlux(device PhysicalParams &P [[buffer(0)]], device const float *u [[buffer(1)]],
                              device const float *v [[buffer(2)]],uint id [[thread_position_in_grid]]) {
    if (id || P.halted || P.finished) return;
    float f=0, magnitude=0;
    for (int j=0;j<P.ny;j++) {
        int k=j*(P.nx+1);
        f+=(u[k+P.nx]-u[k])*P.dy;
        magnitude+=(abs(u[k])+abs(u[k+P.nx]))*P.dy;
    }
    for (int i=0;i<P.nx;i++) {
        float a=v[i], b=v[P.nx*P.ny+i];
        f+=(b-a)*P.dx; magnitude+=(abs(a)+abs(b))*P.dx;
    }
    P.flux=f; P.absoluteFlux=magnitude;
    float perimeter=2*(P.nx*P.dx+P.ny*P.dy);
    if (!isfinite(f) || abs(f)>1e-6f*max(magnitude,P.referenceSpeed*perimeter)) {
        P.halted=1; P.haltReason=3;
    }
}

// Pressure operator of one fluid cell, precomputed once per reset by physicalBuildOperator:
// (K x)_c = Σ_f coef_f (x_c − x_nb(f)) + extra·x_c, preconditioner 1 / (Σ coef + extra). GPU ABI: 48 bytes.
struct OperatorCell { float4 coef; int4 neighbour; float extra, inverseDiagonal, pad0, pad1; };

kernel void physicalBuildOperator(constant PhysicalParams &P [[buffer(0)]], device const uchar *solid [[buffer(1)]],
                                  device OperatorCell *cells [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id >= uint(P.nx * P.ny)) return;
    int i = int(id) % P.nx, j = int(id) / P.nx;
    Grid g{P, solid};
    Coupling k = coupling(g, i, j);
    float hx = 1.0f / (P.dx * P.dx), hy = 1.0f / (P.dy * P.dy);
    OperatorCell c;
    c.coef = float4(k.west * hx, k.east * hx, k.south * hy, k.north * hy);
    int self = int(id);
    c.neighbour = int4(k.west > 0 ? j * P.nx + (P.bcx == 0 ? g.wrapX(i - 1) : i - 1) : self,
                       k.east > 0 ? j * P.nx + (P.bcx == 0 ? g.wrapX(i + 1) : i + 1) : self,
                       k.south > 0 ? (P.bcy == 0 ? g.wrapY(j - 1) : j - 1) * P.nx + i : self,
                       k.north > 0 ? (P.bcy == 0 ? g.wrapY(j + 1) : j + 1) * P.nx + i : self);
    c.extra = 2.0f * k.outlet * hx;
    float d = c.coef.x + c.coef.y + c.coef.z + c.coef.w + c.extra;
    c.inverseDiagonal = solid[id] || d <= 0 ? 0.0f : 1.0f / d;
    c.pad0 = 0; c.pad1 = 0;
    cells[id] = c;
}

static inline float applyCell(device const OperatorCell *cells, device const float *x, int k) {
    OperatorCell c = cells[k];
    float v = x[k];
    return c.coef.x * (v - x[c.neighbour.x]) + c.coef.y * (v - x[c.neighbour.y])
         + c.coef.z * (v - x[c.neighbour.z]) + c.coef.w * (v - x[c.neighbour.w]) + c.extra * v;
}

// Sums `value` over the threadgroup; every thread receives the total. Ends with the scratch free for reuse.
static float2 solveSum(float2 value, threadgroup float2 *scratch, uint tid) {
    scratch[tid] = value;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint s = kSolveThreads / 2; s > 0; s >>= 1) {
        if (tid < s) scratch[tid] += scratch[tid + s];
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    float2 total = scratch[0];
    threadgroup_barrier(mem_flags::mem_threadgroup);
    return total;
}

// Jacobi-preconditioned conjugate gradients for K φ = rhs, run to convergence by ONE threadgroup of 1024 threads.
// Device-memory barriers order the phases, so a solve is a single dispatch that stops at exactly the iteration where
// RMS(r) ≤ tolerance, or at `cap` iterations (then counted unconverged). For singular systems (no outlet) the fluid
// mean of rhs is removed first. Uniform control flow: every thread computes the same α, β and stopping decision.
kernel void physicalCGSolve(constant PhysicalParams &P [[buffer(0)]], device float *rhs [[buffer(1)]],
                            device float *phi [[buffer(2)]], device const uchar *solid [[buffer(3)]],
                            device float *r [[buffer(4)]], device float *z [[buffer(5)]], device float *p [[buffer(6)]],
                            device float *q [[buffer(7)]], device CGState &S [[buffer(8)]], constant uint &cap [[buffer(9)]],
                            device const OperatorCell *cells [[buffer(10)]], device float *gauged [[buffer(11)]],
                            uint tid [[thread_index_in_threadgroup]]) {
    threadgroup float2 scratch[kSolveThreads];
    if (P.halted || P.finished) return;
    const int n = P.nx * P.ny;
    float n_fluid = max(1.0f, P.fluidCount);
    if (P.singular) {
        float2 sum = 0;
        for (int k = int(tid); k < n; k += kSolveThreads) if (!solid[k]) sum.x += rhs[k];
        float mean = solveSum(sum, scratch, tid).x / n_fluid;
        for (int k = int(tid); k < n; k += kSolveThreads) if (!solid[k]) rhs[k] -= mean;
        threadgroup_barrier(mem_flags::mem_device);
    }
    float2 acc = 0;
    for (int k = int(tid); k < n; k += kSolveThreads) {
        if (solid[k]) { r[k] = 0; z[k] = 0; p[k] = 0; q[k] = 0; continue; }
        float res = rhs[k] - applyCell(cells, phi, k);
        float zz = res * cells[k].inverseDiagonal;
        r[k] = res; z[k] = zz; p[k] = zz; acc += float2(res * zz, res * res);
    }
    threadgroup_barrier(mem_flags::mem_device);
    float2 sums = solveSum(acc, scratch, tid);
    float rz = sums.x;
    bool done = sqrt(sums.y / n_fluid) <= P.tolerance;
    uint iterations = 0;
    while (!done && iterations < cap) {
        float2 pq = 0;
        for (int k = int(tid); k < n; k += kSolveThreads) {
            if (solid[k]) continue;
            float qq = applyCell(cells, p, k);
            q[k] = qq; pq.x += p[k] * qq;
        }
        float alpha = rz / solveSum(pq, scratch, tid).x;
        acc = 0;
        for (int k = int(tid); k < n; k += kSolveThreads) {
            if (solid[k]) continue;
            phi[k] += alpha * p[k];
            float res = r[k] - alpha * q[k];
            float zz = res * cells[k].inverseDiagonal;
            r[k] = res; z[k] = zz; acc += float2(res * zz, res * res);
        }
        sums = solveSum(acc, scratch, tid);
        float beta = sums.x / rz;
        rz = sums.x;
        iterations += 1;
        done = sqrt(sums.y / n_fluid) <= P.tolerance || !isfinite(sums.y);
        if (!done) {
            for (int k = int(tid); k < n; k += kSolveThreads) if (!solid[k]) p[k] = z[k] + beta * p[k];
            threadgroup_barrier(mem_flags::mem_device);
        }
    }
    // Publish a mean-zero potential. Keep the original difference pair for
    // gradients and warm starts to avoid rounding both values a second time.
    if (P.singular) {
        float sum=0;
        for (int k=int(tid);k<n;k+=kSolveThreads) if (!solid[k]) sum+=phi[k];
        float offset=solveSum(float2(sum,0),scratch,tid).x/n_fluid;
        for (int k=int(tid);k<n;k+=kSolveThreads) gauged[k]=solid[k] ? 0 : phi[k]-offset;
    }
    if (tid == 0) {
        S.rz = rz; S.rr = sums.y; S.iterations = iterations; S.solves += 1; S.totalIterations += iterations;
        S.peak = max(S.peak, iterations);
        if (!(sqrt(sums.y / n_fluid) <= P.tolerance)) S.unconverged += 1;
    }
}

// ũ −= G φ on faces the projection may change (not the inlet, not blocked, not walls).
kernel void physicalCorrectU(constant PhysicalParams &P [[buffer(0)]], device const float *phi [[buffer(1)]],
                             device const uchar *solid [[buffer(2)]], device float *u [[buffer(3)]],
                             uint id [[thread_position_in_grid]]) {
    if (P.halted || P.finished) return;
    int stride = P.nx + 1;
    if (id >= uint(stride * P.ny)) return;
    int i = int(id) % stride, j = int(id) / stride;
    Grid g{P, solid};
    if (g.uBlocked(i, j) || (P.bcx != 1 && i == P.nx) || (P.bcx != 0 && i == 0)) return;
    float east, west;
    if (P.bcx == 1 && i == P.nx) { west = phi[j * P.nx + P.nx - 1]; east = -west; }         // outlet φ = 0
    else { east = phi[j * P.nx + (P.bcx == 0 ? g.wrapX(i) : i)]; west = phi[j * P.nx + (P.bcx == 0 ? g.wrapX(i - 1) : i - 1)]; }
    u[id] -= (east - west) / P.dx;
}

kernel void physicalCorrectV(constant PhysicalParams &P [[buffer(0)]], device const float *phi [[buffer(1)]],
                             device const uchar *solid [[buffer(2)]], device float *v [[buffer(3)]],
                             uint id [[thread_position_in_grid]]) {
    if (P.halted || P.finished) return;
    if (id >= uint(P.nx * (P.ny + 1))) return;
    int i = int(id) % P.nx, j = int(id) / P.nx;
    Grid g{P, solid};
    if (g.vBlocked(i, j) || j == P.ny || (P.bcy != 0 && j == 0)) return;
    float north = phi[(P.bcy == 0 ? g.wrapY(j) : j) * P.nx + i], south = phi[(P.bcy == 0 ? g.wrapY(j - 1) : j - 1) * P.nx + i];
    v[id] -= (north - south) / P.dy;
}

// MARK: time step and diagnostics

// One thread: Δt = min(C / rate, D / (ν(1/Δx² + 1/Δy²)), t_end − t); halts on a non-finite rate or collapse.
kernel void physicalTimeStep(device PhysicalParams &P [[buffer(0)]], uint id [[thread_position_in_grid]]) {
    if (id != 0 || P.halted || P.finished) return;
    if (P.dt > 0) P.previousDt = P.dt;
    float advective = P.rate > 0 ? P.courant / P.rate : INFINITY;
    float viscous = P.nu > 0 ? P.diffusion / (P.nu * (1.0f / (P.dx * P.dx) + 1.0f / (P.dy * P.dy))) : INFINITY;
    // Reproduce the cavity qualification's unit-time checkpoints even
    // when an interactive command buffer spans several output intervals.
    float target = P.bcx == 2 ? min(P.endTime, floor(P.time)+1.f) : P.endTime;
    float dt = min(min(advective, viscous), target - P.time);
    if (!isfinite(P.rate)) { P.halted = 1; P.haltReason = 1; P.dt = 0; return; }
    if (P.initialDt == 0) P.initialDt = min(advective, viscous);
    if (P.endTime - P.time > 1e-6f * P.initialDt && min(advective, viscous) < 1e-7f * P.initialDt) { P.halted = 1; P.haltReason = 2; P.dt = 0; return; }
    P.dt = max(dt, 0.0f);
    if (P.dt <= 0) P.finished = 1;
}

// Single threadgroup of 512: per-step record and the rate for the next Δt. `advanceTime` adds Δt first.
kernel void physicalDiagnostics(device PhysicalParams &P [[buffer(0)]], device const float *u [[buffer(1)]],
                                device const float *v [[buffer(2)]], device const uchar *solid [[buffer(3)]],
                                device const CGState &S [[buffer(4)]], device PhysicalRecord *history [[buffer(5)]],
                                constant uint &capacity [[buffer(6)]], constant uint &advanceTime [[buffer(7)]],
                                constant uint &shear [[buffer(8)]],
                                uint tid [[thread_index_in_threadgroup]]) {
    threadgroup float4 a[512];
    threadgroup float4 b[512];
    Grid g{P, solid};
    float energy = 0, rate = 0, divSq = 0, divMax = 0, inlet = 0, outlet = 0, speed = 0;
    int stride = P.nx + 1;
    for (int k = int(tid); k < stride * P.ny; k += 512) {
        int i = k % stride;
        if (P.bcx == 0 && i == P.nx) continue;
        float x = u[k];
        energy += 0.5f * x * x;
        if (P.bcx == 1 && i == 0) inlet += x * P.dy;
        if (P.bcx == 1 && i == P.nx) outlet += x * P.dy;
    }
    for (int k = int(tid); k < P.nx * (P.ny + 1); k += 512) {
        int j = k / P.nx;
        if (P.bcy == 0 && j == P.ny) continue;
        energy += 0.5f * v[k] * v[k];
        // No inlet on a periodic shear grid; use its record lane for E_v.
        if (shear) inlet += 0.5f * v[k] * v[k] * P.dx * P.dy;
    }
    for (int k = int(tid); k < P.nx * P.ny; k += 512) {
        int i = k % P.nx, j = k / P.nx;
        // Rate from the faces of each cell: the largest |u| on its x-faces and |v| on its y-faces.
        float uMax = max(abs(g.U(u, i, j)), abs(g.U(u, i + 1, j))), vMax = max(abs(g.V(v, i, j)), abs(g.V(v, i, j + 1)));
        rate = max(rate, uMax / P.dx + vMax / P.dy);
        speed = max(speed, length(float2(0.5f * (g.U(u, i, j) + g.U(u, i + 1, j)), 0.5f * (g.V(v, i, j) + g.V(v, i, j + 1)))));
        if (solid[k]) continue;
        float d = (g.U(u, i + 1, j) - g.U(u, i, j)) / P.dx + (g.V(v, i, j + 1) - g.V(v, i, j)) / P.dy;
        divSq += d * d; divMax = max(divMax, abs(d));
    }
    a[tid] = float4(energy, divSq, inlet, outlet);
    b[tid] = float4(rate, divMax, speed, 0);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint s = 256; s > 0; s >>= 1) {
        if (tid < s) { a[tid] += a[tid + s]; b[tid] = max(b[tid], b[tid + s]); }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid != 0) return;
    float4 sums = a[0], maxima = b[0];
    float fluid = P.fluidCount, previousRate = P.rate;
    // A step with Δt = 0 (the run already reached its end time) is not counted and leaves the history unchanged.
    if (advanceTime && (P.halted || P.dt <= 0)) return;
    if (advanceTime) { P.time += P.dt; P.step += 1; }
    P.rate = isfinite(maxima.x) && isfinite(sums.x) ? maxima.x : NAN;
    PhysicalRecord r;
    r.time = P.time; r.dt = advanceTime ? P.dt : 0; r.energy = sums.x * P.dx * P.dy; r.rate = maxima.x;
    r.divergenceRMS = sqrt(sums.y / max(1.0f, fluid)); r.divergenceMax = maxima.y;
    r.inletFlux = sums.z; r.outletFlux = sums.w;
    r.probeU = u[P.probeU]; r.probeV = v[P.probeV];
    r.iterations = float(S.totalIterations); r.unconverged = float(S.unconverged);
    r.advectiveNumber = r.dt * max(previousRate, maxima.x); r.diffusionNumber = r.dt * P.nu * (1.0f / (P.dx * P.dx) + 1.0f / (P.dy * P.dy));
    r.maxSpeed = maxima.z; r.step = float(P.step);
    history[P.step % capacity] = r;
}

// MARK: canvas (Fluid Lab F5)

// Cell-centre vorticity (mean of the four corner values), speed and the solid flag, row 0 at the top for display.
kernel void physicalDisplay(constant PhysicalParams &P [[buffer(0)]], device const float *u [[buffer(1)]],
                            device const float *v [[buffer(2)]], device const uchar *solid [[buffer(3)]],
                            texture2d<float, access::write> out [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(P.nx) || gid.y >= uint(P.ny)) return;
    int i = int(gid.x), j = int(gid.y);
    Grid g{P, solid};
    float uc = 0.5f * (g.U(u, i, j) + g.U(u, i + 1, j)), vc = 0.5f * (g.V(v, i, j) + g.V(v, i, j + 1));
    float omega = 0;
    for (int dj = 0; dj <= 1; dj++) for (int di = 0; di <= 1; di++) {
        int a = i + di, b = j + dj;
        omega += (g.V(v, a, b) - g.V(v, a - 1, b)) / P.dx - (g.U(u, a, b) - g.U(u, a, b - 1)) / P.dy;
    }
    out.write(float4(0.25f * omega, length(float2(uc, vc)), solid[j * P.nx + i] ? 1.0f : 0.0f, 0), uint2(i, P.ny - 1 - j));
}

struct PhysicalCanvasOut { float4 position [[position]]; float2 uv; };

vertex PhysicalCanvasOut physicalCanvasVertex(uint vid [[vertex_id]]) {
    const float2 corners[6] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(-1, 1), float2(1, -1), float2(1, 1) };
    PhysicalCanvasOut o;
    o.position = float4(corners[vid], 0, 1);
    o.uv = float2(0.5f * (corners[vid].x + 1), 0.5f * (1 - corners[vid].y));
    return o;
}

// style.x: 0 vorticity on a diverging scale of ±style.y, 1 speed on a sequential scale up to style.z. Solids are grey.
// style.w: copies of the domain across the canvas (a periodic channel is tiled along the flow; 1 otherwise).
fragment float4 physicalCanvasFragment(PhysicalCanvasOut in [[stage_in]], texture2d<float> field [[texture(0)]],
                                       texture2d<float> psi [[texture(1)]],
                                       constant float4 &style [[buffer(0)]]) {
    constexpr sampler s(filter::nearest, s_address::repeat, t_address::clamp_to_edge);
    float4 value = field.sample(s, float2(in.uv.x * max(1.0f, style.w), in.uv.y));
    if (value.z > 0.5f) return float4(0.30, 0.30, 0.32, 1);
    float3 color;
    if (style.x < 0.5f) {
        float t = clamp(value.x / max(1e-6f, style.y), -1.0f, 1.0f);
        color = mix(float3(0.88), t < 0 ? float3(0.08, 0.35, 0.85) : float3(0.95, 0.38, 0.06), abs(t));
    } else {
        float t = saturate(value.y / max(1e-6f, style.z));
        color = t < 0.5 ? mix(float3(0.09, 0.02, 0.18), float3(0.02, 0.65, 0.60), t * 2) : mix(float3(0.02, 0.65, 0.60), float3(1, 0.92, 0.20), (t - 0.5) * 2);
    }
    if (style.x < 0) {
        constexpr sampler smooth(filter::linear,address::repeat);
        float2 uv=float2(in.uv.x,1-in.uv.y)+0.5f/float2(psi.get_width(),psi.get_height());
        float q=psi.sample(smooth,uv).x*5;
        float width=fwidth(q);
        float distance=abs(q-round(q));
        if (width>1e-7f) color=mix(color,float3(0.06),1-smoothstep(0.45f,1.15f,distance/width));
    }
    return float4(color, 1);
}
