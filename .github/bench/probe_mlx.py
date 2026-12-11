"""MLX on this machine: default device, Metal, and a matmul on GPU and CPU."""
import json
import time

import mlx.core as mx

out = {"mlx": mx.__version__, "default_device": str(mx.default_device())}
try:
    out["metal_available"] = bool(mx.metal.is_available())
except Exception as e:  # noqa: BLE001
    out["metal_available_error"] = repr(e)
for name in ("device_info",):
    for owner in (mx, getattr(mx, "metal", None)):
        fn = getattr(owner, name, None) if owner is not None else None
        if fn is None:
            continue
        try:
            out["device_info"] = {k: v if isinstance(v, (int, float, str, bool)) else str(v) for k, v in fn().items()}
            break
        except Exception as e:  # noqa: BLE001
            out["device_info_error"] = repr(e)


def matmul(device, dtype, n=2048, reps=10):
    with mx.stream(device):
        mx.random.seed(0)
        a = mx.random.normal((n, n)).astype(dtype)
        b = mx.random.normal((n, n)).astype(dtype)
        c = a @ b
        mx.eval(c)
        start = time.perf_counter()
        for _ in range(reps):
            c = a @ b
            mx.eval(c)
        dt = (time.perf_counter() - start) / reps
    return c, {"n": n, "dtype": str(dtype), "ms": dt * 1000, "gflops": 2 * n**3 / dt / 1e9}


results = {}
for label, device in (("gpu", mx.gpu), ("cpu", mx.cpu)):
    for dtype in (mx.float32, mx.float16):
        key = f"{label}_{str(dtype).split('.')[-1]}"
        try:
            c, r = matmul(device, dtype)
            results[key] = r
            results[key + "_out"] = c
        except Exception as e:  # noqa: BLE001
            results[key] = {"error": repr(e)}
if "gpu_float32_out" in results and "cpu_float32_out" in results:
    g, c = results["gpu_float32_out"], results["cpu_float32_out"]
    out["gpu_cpu_max_rel_diff_f32"] = float(mx.max(mx.abs(g - c)) / mx.max(mx.abs(c)))
out["matmul"] = {k: v for k, v in results.items() if not k.endswith("_out")}
print(json.dumps(out, indent=2, sort_keys=True))
