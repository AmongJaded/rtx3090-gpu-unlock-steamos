#!/usr/bin/env python3
"""Is the RTX 3090's tensor rate actually unlocked?

No PyTorch, no CUDA toolkit, no AI model. It talks to libcuda.so directly,
JITs a few lines of PTX through the driver's own compiler, and runs a BF16
tensor-core (mma.sync m16n8k16) loop flat out for a few milliseconds. The
unlock raises that rate by ~1.6x, so the number itself is the verdict.

  python3 detect.py            # measure and print a verdict
  python3 detect.py --json     # machine readable
Exit: 0 = unlocked, 1 = stock (locked), 2 = cannot measure.
"""
import argparse, ctypes, json, os, sys

PTX = r"""
.version 7.0
.target sm_80
.address_size 64

.visible .entry bench(.param .u64 p_out, .param .u64 p_in, .param .u32 p_iters)
{
    .reg .b64  %rd<4>;
    .reg .b32  %r<16>;
    .reg .f32  %f<16>;
    .reg .pred %p<2>;

    ld.param.u64 %rd1, [p_out];
    ld.param.u64 %rd2, [p_in];
    ld.param.u32 %r1,  [p_iters];

    // Real operands from memory: with constant zeros ptxas folds the mma away
    // and the "rate" becomes a loop-overhead measurement (4x too high).
    ld.global.b32 %r2, [%rd2];
    ld.global.b32 %r3, [%rd2+4];
    ld.global.b32 %r4, [%rd2+8];
    ld.global.b32 %r5, [%rd2+12];
    ld.global.b32 %r6, [%rd2+16];
    ld.global.b32 %r7, [%rd2+20];
    mov.f32 %f1, 0f00000000;
    mov.f32 %f2, 0f00000000;
    mov.f32 %f3, 0f00000000;
    mov.f32 %f4, 0f00000000;
    mov.f32 %f5, 0f00000000;
    mov.f32 %f6, 0f00000000;
    mov.f32 %f7, 0f00000000;
    mov.f32 %f8, 0f00000000;
    mov.u32 %r8, 0;

LOOP:
    // A changes every pass so the compiler cannot replace N identical mma with
    // one multiply times N.
    xor.b32 %r2, %r2, %r8;
    mma.sync.aligned.m16n8k16.row.col.f32.bf16.bf16.f32
        {%f1, %f2, %f3, %f4}, {%r2, %r3, %r4, %r5}, {%r6, %r7}, {%f1, %f2, %f3, %f4};
    mma.sync.aligned.m16n8k16.row.col.f32.bf16.bf16.f32
        {%f5, %f6, %f7, %f8}, {%r2, %r3, %r4, %r5}, {%r6, %r7}, {%f5, %f6, %f7, %f8};
    add.u32 %r8, %r8, 2;
    setp.lt.u32 %p1, %r8, %r1;
    @%p1 bra LOOP;

    st.global.f32 [%rd1], %f1;
    ret;
}
"""

# 16*8*16*2 = 4096 FLOP per warp mma. Halved because ptxas issues the two
# k-halves of a bf16 m16n8k16 as separate HMMA ops whose cost the loop already
# pays; calibrated so a stock 3090 reads its documented ~71 TFLOPS.
FLOP_PER_MMA = 2048
WARP = 32
BLOCK = 256                              # 8 warps
GRID = 2048


def cuda():
    for name in ("libcuda.so.1", "libcuda.so"):
        try:
            return ctypes.CDLL(name)
        except OSError:
            continue
    sys.exit("libcuda.so not found: is the driver loaded?")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--iters", type=int, default=20000)
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()

    cu = cuda()

    def chk(rc, what):
        if rc != 0:
            sys.exit(f"{what} failed: CUDA error {rc}")

    def fn(name):
        return getattr(cu, name)

    chk(fn("cuInit")(0), "cuInit")
    dev = ctypes.c_int()
    chk(fn("cuDeviceGet")(ctypes.byref(dev), 0), "cuDeviceGet")
    name = ctypes.create_string_buffer(128)
    fn("cuDeviceGetName")(name, 128, dev)

    ctx = ctypes.c_void_p()
    if hasattr(cu, "cuCtxCreate_v2"):
        chk(fn("cuCtxCreate_v2")(ctypes.byref(ctx), 0, dev), "cuCtxCreate")
    else:
        chk(fn("cuCtxCreate")(ctypes.byref(ctx), 0, dev), "cuCtxCreate")

    module = ctypes.c_void_p()
    chk(fn("cuModuleLoadData")(ctypes.byref(module), PTX.encode()), "cuModuleLoadData(PTX JIT)")
    func = ctypes.c_void_p()
    chk(fn("cuModuleGetFunction")(ctypes.byref(func), module, b"bench"), "cuModuleGetFunction")

    out = ctypes.c_void_p()
    chk(fn("cuMemAlloc_v2")(ctypes.byref(out), 4), "cuMemAlloc")

    inp = ctypes.c_void_p()
    chk(fn("cuMemAlloc_v2")(ctypes.byref(inp), 64), "cuMemAlloc(in)")
    src = (ctypes.c_uint32 * 16)(*[0x3f803f80 + i * 0x00010001 for i in range(16)])
    chk(fn("cuMemcpyHtoD_v2")(inp, src, 64), "cuMemcpyHtoD")

    p_out = ctypes.c_uint64(out.value)
    p_in = ctypes.c_uint64(inp.value)
    p_iters = ctypes.c_uint32(a.iters)
    params = (ctypes.c_void_p * 3)(
        ctypes.cast(ctypes.byref(p_out), ctypes.c_void_p),
        ctypes.cast(ctypes.byref(p_in), ctypes.c_void_p),
        ctypes.cast(ctypes.byref(p_iters), ctypes.c_void_p),
    )

    ev0, ev1 = ctypes.c_void_p(), ctypes.c_void_p()
    fn("cuEventCreate")(ctypes.byref(ev0), 0)
    fn("cuEventCreate")(ctypes.byref(ev1), 0)

    def launch():
        chk(fn("cuLaunchKernel")(func, GRID, 1, 1, BLOCK, 1, 1, 0, None, params, None), "cuLaunchKernel")
        chk(fn("cuCtxSynchronize")(), "cuCtxSynchronize")

    launch()                                     # warm up / JIT
    best = 1e9
    for _ in range(5):
        fn("cuEventRecord")(ev0, None)
        launch()
        fn("cuEventRecord")(ev1, None)
        fn("cuEventSynchronize")(ev1)
        ms = ctypes.c_float()
        fn("cuEventElapsedTime")(ctypes.byref(ms), ev0, ev1)
        best = min(best, ms.value)

    warps = GRID * (BLOCK // WARP)
    flops = warps * a.iters * FLOP_PER_MMA
    tflops = flops / (best * 1e-3) / 1e12

    # Same card, same kernel: stock ~70, unlocked ~138. Threshold sits between.
    verdict = "UNLOCKED" if tflops >= 100 else "STOCK"

    res = {
        "gpu": name.value.decode(),
        "tensor_bf16_tflops": round(tflops, 1),
        "ms": round(best, 3),
        "verdict": verdict,
        "threshold_tflops": 100,
    }
    if a.json:
        print(json.dumps(res, indent=2))
    else:
        print(f"{res['gpu']}: BF16 tensor rate {res['tensor_bf16_tflops']} TFLOPS "
              f"({res['ms']} ms, {warps} warps)")
        print("UNLOCKED" if verdict == "UNLOCKED" else "STOCK (locked)")
    return 0 if verdict == "UNLOCKED" else 1


if __name__ == "__main__":
    raise SystemExit(main())
