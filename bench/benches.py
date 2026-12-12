#!/usr/bin/env python3
"""GPU throughput + thermal suite for the RTX 3090 unlock test.

Measures the paths the unlock claims to change (BF16/FP16 tensor core rate)
plus paths it should not change, and samples temps/power/clocks during load.

  python benches.py --label unlocked --json-out results/unlocked.json
"""
import argparse, json, subprocess, threading, time

import torch

SMI = ["nvidia-smi", "--query-gpu=temperature.gpu,power.draw,clocks.sm,utilization.gpu,mx",
       "--format=csv,noheader,nounits"]


def smi_query(fields):
    out = subprocess.run(["nvidia-smi", f"--query-gpu={fields}", "--format=csv,noheader,nounits"],
                         capture_output=True, text=True).stdout.strip()
    return [x.strip() for x in out.splitlines()[0].split(",")]


class Sampler(threading.Thread):
    """Poll clocks/temp/power while a benchmark runs; keep the peaks."""
    def __init__(self):
        super().__init__(daemon=True)
        self.stop = False
        self.temp = self.power = self.clock = 0
    def run(self):
        while not self.stop:
            try:
                t, p, c = smi_query("temperature.gpu,power.draw,clocks.sm")
                self.temp = max(self.temp, int(float(t)))
                self.power = max(self.power, float(p))
                self.clock = max(self.clock, int(float(c)))
            except Exception:
                pass
            time.sleep(0.3)


def timed(fn, warmup=3, iters=20):
    """Milliseconds per call, with the GPU actually busy (no async escape)."""
    for _ in range(warmup):
        fn()
    torch.cuda.synchronize()
    start, end = torch.cuda.Event(True), torch.cuda.Event(True)
    start.record()
    for _ in range(iters):
        fn()
    end.record()
    torch.cuda.synchronize()
    return start.elapsed_time(end) / iters


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--label", required=True)
    ap.add_argument("--size", type=int, default=8192)
    ap.add_argument("--json-out", default="")
    a = ap.parse_args()

    torch.backends.cuda.matmul.allow_bf16_reduced_precision_reduction = False
    torch.backends.cuda.matmul.allow_fp16_reduced_precision_reduction = False

    dev = torch.device("cuda")
    n = a.size
    res = {
        "label": a.label,
        "gpu": torch.cuda.get_device_name(0),
        "torch": torch.__version__,
        "cuda": torch.version.cuda,
        "size": n,
        "pcie": dict(zip(("gen", "width"), smi_query("pcie.link.gen.current,pcie.link.width.current"))),
        "power_limit_w": float(smi_query("power.limit")[0]),
        "idle_temp_c": int(float(smi_query("temperature.gpu")[0])),
        "benches": {},
    }

    def gemm(dtype):
        x = torch.randn(n, n, device=dev, dtype=dtype)
        y = torch.randn(n, n, device=dev, dtype=dtype)
        out = torch.empty(n, n, device=dev, dtype=dtype)
        f = lambda: torch.matmul(x, y, out=out)
        ms = timed(f)
        return {"ms": round(ms, 3), "tflops": round(2 * n ** 3 / (ms * 1e-3) / 1e12, 1)}

    s = Sampler()
    s.start()
    for name, dtype in (("bf16", torch.bfloat16), ("fp16", torch.float16), ("fp32", torch.float32)):
        res["benches"][name] = gemm(dtype)
    torch.backends.cuda.matmul.allow_tf32 = True
    res["benches"]["tf32"] = gemm(torch.float32)
    torch.backends.cuda.matmul.allow_tf32 = False

    # integer tensor-core path (this is what the IMLA4 unlock is adjacent to)
    try:
        n8 = 4096
        x8 = torch.randint(-120, 120, (n8, n8), device=dev, dtype=torch.int8)
        w8 = torch.randint(-120, 120, (n8, n8), device=dev, dtype=torch.int8)
        ms = timed(lambda: torch._int_mm(x8, w8), warmup=2, iters=10)
        res["benches"]["int8_4096"] = {"ms": round(ms, 3),
                                       "tops": round(2 * n8 ** 3 / (ms * 1e-3) / 1e12, 1)}
    except Exception as e:
        res["benches"]["int8_4096"] = {"error": str(e)[:120]}

    # memory bandwidth: an unlock must not change this, so it is a control
    gb = 2 ** 30 // 4
    x = torch.empty(gb, device=dev, dtype=torch.float32)
    ms = timed(lambda: x.clone(), warmup=2, iters=10)
    res["benches"]["memcpy_gbs"] = round(2 * gb * 4 / (ms * 1e-3) / 1e9, 1)

    # numerics gate: speed is worthless if the results are wrong
    with torch.no_grad():
        bf = torch.randn(1024, 1024, device=dev, dtype=torch.bfloat16)
        ref = torch.matmul(bf.float(), bf.float())
        got = torch.matmul(bf, bf).float()
        err = (got - ref).abs().max().item()
        res["numerics"] = {"max_abs_err": round(err, 4), "ref_max": round(ref.abs().max().item(), 1),
                           "correct": bool(err < 0.05 * ref.abs().max().item())}

    s.stop = True
    s.join(timeout=2)
    res["load"] = {"max_temp_c": s.temp, "max_power_w": round(s.power, 1), "max_clock_mhz": s.clock}

    print(json.dumps(res, indent=2))
    if a.json_out:
        import os
        os.makedirs(os.path.dirname(a.json_out) or ".", exist_ok=True)
        json.dump(res, open(a.json_out, "w"), indent=2)
    return 0 if res["numerics"]["correct"] else 2


if __name__ == "__main__":
    raise SystemExit(main())
