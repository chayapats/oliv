"""Summarize run.sh output: time to text, decode time, accuracy and the load,
CPU and memory recorded beside each pass. Also writes copies of the per-clip
results without the reference text (FLEURS sentences stay out of artifacts).

Usage: summarize.py OUT_DIR
"""
import json
import re
import statistics
import sys
from pathlib import Path

OUT = Path(sys.argv[1])
ENGINE_PROCESSES = ("oliv-sidecar", "oliv-inference")


def quantile(values, q):
    values = sorted(values)
    if not values:
        return None
    pos = (len(values) - 1) * q
    lo, hi = int(pos), min(int(pos) + 1, len(values) - 1)
    return values[lo] + (values[hi] - values[lo]) * (pos - lo)


def mem_mb(text):
    m = re.match(r"([\d.]+)([BKMGT])", text)
    if not m:
        return None
    scale = {"B": 1 / 1048576, "K": 1 / 1024, "M": 1, "G": 1024, "T": 1048576}[m.group(2)]
    return float(m.group(1)) * scale


def parse_top(path, pids):
    """One record per sample: load, CPU, PhysMem used and the footprint of the
    pass's own processes (by pid, so other processes never count)."""
    samples, cur = [], None
    for line in path.read_text(errors="replace").splitlines():
        if line.startswith("Processes:"):
            if cur:
                samples.append(cur)
            cur = {"engine_mb": {}}
        elif cur is None:
            continue
        elif line.startswith("Load Avg:"):
            cur["load1"] = float(line.split(":")[1].split(",")[0])
        elif line.startswith("CPU usage:"):
            nums = re.findall(r"([\d.]+)% (user|sys|idle)", line)
            parts = {k: float(v) for v, k in nums}
            cur["cpu_busy_pct"] = parts.get("user", 0) + parts.get("sys", 0)
        elif line.startswith("PhysMem:"):
            m = re.search(r"PhysMem: (\S+) used", line)
            cur["physmem_used_mb"] = mem_mb(m.group(1)) if m else None
            m = re.search(r"(\S+) compressor", line)
            cur["compressor_mb"] = mem_mb(m.group(1)) if m else None
        else:
            cols = line.split()
            if len(cols) >= 4 and cols[0].isdigit() and int(cols[0]) in pids:
                command = " ".join(cols[1:-2])
                name = next((n for n in ENGINE_PROCESSES if command.startswith(n[:16])), "oliv-dev")
                mb = mem_mb(cols[-1])
                if mb is not None:
                    cur["engine_mb"][name] = cur["engine_mb"].get(name, 0) + mb
    if cur:
        samples.append(cur)
    # The first sample has no CPU history; drop it when there are others.
    return samples[1:] if len(samples) > 1 else samples


def env(path):
    out = {}
    for line in path.read_text().splitlines():
        if ": " in line:
            k, v = line.split(": ", 1)
            out[k] = v
    return out


def pass_summary(name):
    report = json.loads((OUT / "raw" / f"{name}.json").read_text())
    clips = report["clips"]
    lat = [c["latency_s"] for c in clips if isinstance(c.get("latency_s"), (int, float))]
    stt = [c["t_stt"] for c in clips if isinstance(c.get("t_stt"), (int, float))]
    cln = [c["t_cleanup"] for c in clips if isinstance(c.get("t_cleanup"), (int, float))]
    llm = [c for c in clips if c.get("llm_ran") is True]
    llm_lat = [c["latency_s"] for c in llm]
    pid_file = OUT / "passes" / f"{name}.pids"
    pids = {int(x) for x in pid_file.read_text().split()} if pid_file.exists() else set()
    samples = parse_top(OUT / "passes" / f"{name}.top", pids)
    engine_total = [sum(s["engine_mb"].values()) for s in samples if s["engine_mb"]]
    per_process = {
        p: max((s["engine_mb"].get(p, 0) for s in samples), default=0) for p in ENGINE_PROCESSES + ("oliv-dev",)
    }
    loads = [s["load1"] for s in samples if "load1" in s]
    cpu = [s["cpu_busy_pct"] for s in samples if "cpu_busy_pct" in s]
    phys = [s["physmem_used_mb"] for s in samples if s.get("physmem_used_mb")]
    comp = [s["compressor_mb"] for s in samples if s.get("compressor_mb") is not None]
    e = env(OUT / "passes" / f"{name}.env")
    return {
        "name": name,
        "engine": report["engine"],
        "exit": e.get("exit"),
        "wall_s": float(e.get("wall_s", "nan")),
        "clips": len(clips),
        "time_to_text_s": {"median": quantile(lat, 0.5), "p90": quantile(lat, 0.9), "mean": statistics.fmean(lat) if lat else None},
        "decode_s": {"median": quantile(stt, 0.5), "p90": quantile(stt, 0.9), "mean": statistics.fmean(stt) if stt else None},
        "cleanup_s": {"median": quantile(cln, 0.5), "p90": quantile(cln, 0.9)},
        "llm_ran": len(llm),
        "time_to_text_when_llm_ran_s": {"median": quantile(llm_lat, 0.5), "p90": quantile(llm_lat, 0.9)},
        "cleanup_errors": sum(1 for c in clips if c.get("cleanup_error")),
        "guardrail_flags": sum(1 for c in clips if c.get("guardrail_flag")),
        "mean_wer": report["overall"]["mean_wer"],
        "mean_cer": report["overall"]["mean_cer"],
        "peak_engine_footprint_mb": max(engine_total) if engine_total else None,
        "peak_footprint_by_process_mb": per_process,
        "load1": {"start": e.get("start_loadavg"), "mean": statistics.fmean(loads) if loads else None, "max": max(loads) if loads else None},
        "cpu_busy_pct": {"mean": statistics.fmean(cpu) if cpu else None, "max": max(cpu) if cpu else None},
        "physmem_used_mb_max": max(phys) if phys else None,
        "compressor_mb_max": max(comp) if comp else None,
        "swap": {"start": e.get("start_swap"), "end": e.get("end_swap")},
        "samples": len(samples),
    }


def strip(name):
    report = json.loads((OUT / "raw" / f"{name}.json").read_text())
    for clip in report["clips"]:
        for key in ("reference", "keywords"):
            clip.pop(key, None)
    dest = OUT / "transcripts"
    dest.mkdir(exist_ok=True)
    (dest / f"{name}.json").write_text(json.dumps(report, ensure_ascii=False, indent=1))


names = sorted(p.stem for p in (OUT / "raw").glob("*.json"))
passes = {}
for name in names:
    passes[name] = pass_summary(name)
    strip(name)

engines = {}
for engine in sorted({p["engine"] for p in passes.values()}):
    main = [n for n, p in passes.items() if p["engine"] == engine and not n.startswith("warm")]
    lat, stt = [], []
    for n in main:
        clips = json.loads((OUT / "raw" / f"{n}.json").read_text())["clips"]
        lat += [c["latency_s"] for c in clips]
        stt += [c["t_stt"] for c in clips if isinstance(c.get("t_stt"), (int, float))]
    engines[engine] = {
        "passes": main,
        "time_to_text_s": {"median": quantile(lat, 0.5), "p90": quantile(lat, 0.9)},
        "decode_s": {"median": quantile(stt, 0.5), "p90": quantile(stt, 0.9)},
        "peak_engine_footprint_mb": max((passes[n]["peak_engine_footprint_mb"] or 0) for n in main) if main else None,
        "mean_wer": [passes[n]["mean_wer"] for n in main],
        "mean_cer": [passes[n]["mean_cer"] for n in main],
    }

summary = {"passes": passes, "engines": engines}
(OUT / "summary.json").write_text(json.dumps(summary, indent=1))

rows = ["| Pass | Engine | Clips | Time to text median / p90 (s) | Decode median / p90 (s) | LLM ran | Cleanup errors | WER | CER | Peak engine MB | Load mean / max | CPU busy mean % | Swap end |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|"]
f = lambda x, d=3: "n/a" if x is None else f"{x:.{d}f}"
for n, p in passes.items():
    rows.append(
        f"| {n} | {p['engine']} | {p['clips']} | {f(p['time_to_text_s']['median'])} / {f(p['time_to_text_s']['p90'])} "
        f"| {f(p['decode_s']['median'])} / {f(p['decode_s']['p90'])} | {p['llm_ran']} | {p['cleanup_errors']} "
        f"| {f(p['mean_wer'])} | {f(p['mean_cer'])} | {f(p['peak_engine_footprint_mb'], 0)} "
        f"| {f(p['load1']['mean'], 2)} / {f(p['load1']['max'], 2)} | {f(p['cpu_busy_pct']['mean'], 1)} | {(p['swap']['end'] or '').split('used = ')[-1].split(' ')[0]} |"
    )
rows.append("")
for e, s in engines.items():
    rows.append(f"- **{e}** ({', '.join(s['passes'])}): time to text median {f(s['time_to_text_s']['median'])} s, "
                f"p90 {f(s['time_to_text_s']['p90'])} s; decode median {f(s['decode_s']['median'])} s; "
                f"peak engine footprint {f(s['peak_engine_footprint_mb'], 0)} MB")
(OUT / "summary.md").write_text("\n".join(rows) + "\n")
print("\n".join(rows))
