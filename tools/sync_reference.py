"""Reference implementation of the sync measurement used in DrumReelsCore/SyncAnalyzer.swift.

This mirrors SyncAnalyzer.estimateOffset (normalized cross-correlation over +/- max_lag with
parabolic peak refinement) so the method can be checked on machines without Apple tooling.
It checks the *algorithm* only. It does not decode video files and does not test the Swift code.

Usage on two mono WAV files (16-bit PCM or 32-bit float, same sample rate):
    python sync_reference.py reference.wav candidate.wav [--window 4] [--max-lag-ms 100]
"""
from __future__ import annotations

import argparse
import sys
import wave

import numpy as np


def estimate_offset(reference: np.ndarray, candidate: np.ndarray, max_lag: int):
    """Return (lag_samples, correlation, hit_limit). Positive lag = candidate is late."""
    r = np.asarray(reference, dtype=np.float64)
    c = np.asarray(candidate, dtype=np.float64)
    if r.size == 0 or c.size == 0 or max_lag < 0:
        return 0.0, 0.0, True
    pr = np.concatenate([[0.0], np.cumsum(r * r)])
    pc = np.concatenate([[0.0], np.cumsum(c * c)])
    scores = np.full(2 * max_lag + 1, -2.0)
    for lag in range(-max_lag, max_lag + 1):
        r_start, c_start = max(0, -lag), max(0, lag)
        n = min(r.size - r_start, c.size - c_start)
        if n <= 64:
            continue
        dot = float(np.dot(r[r_start:r_start + n], c[c_start:c_start + n]))
        er = pr[r_start + n] - pr[r_start]
        ec = pc[c_start + n] - pc[c_start]
        denom = np.sqrt(er * ec)
        scores[lag + max_lag] = dot / denom if denom > 0 else 0.0
    best = int(np.argmax(scores))
    refined = float(best)
    if 0 < best < scores.size - 1:
        a, b, cc = scores[best - 1], scores[best], scores[best + 1]
        d = a - 2 * b + cc
        if d < 0:
            refined += 0.5 * (a - cc) / d
    hit_limit = best in (0, scores.size - 1)
    return refined - max_lag, float(scores[best]), hit_limit


# Proposed floor (not an agreed tolerance): below it the peak is treated as unreliable.
MIN_RELIABLE_CORRELATION = 0.3


def is_reliable(correlation: float, hit_limit: bool) -> bool:
    return correlation >= MIN_RELIABLE_CORRELATION and not hit_limit


def measure(reference: np.ndarray, candidate: np.ndarray, rate: float, window_s: float = 4.0,
            max_lag_ms: float = 100.0):
    """Start and end window offsets in ms plus drift, mirroring SyncAnalyzer.measure."""
    duration = min(reference.size, candidate.size) / rate
    window = min(window_s, duration / 2)
    end_start = max(0.0, duration - window - 0.05)
    max_lag = int(max_lag_ms / 1000 * rate)
    out = {}
    for name, start in (("start", 0.0), ("end", end_start)):
        a, b = int(start * rate), int((start + window) * rate)
        lag, corr, limit = estimate_offset(reference[a:b], candidate[a:b], max_lag)
        out[name] = {"window_start_s": start, "offset_ms": lag / rate * 1000, "correlation": corr,
                     "hit_search_limit": limit, "reliable": is_reliable(corr, limit)}
    out["drift_ms"] = out["end"]["offset_ms"] - out["start"]["offset_ms"]
    return out


def read_wav_mono(path: str):
    with wave.open(path, "rb") as w:
        rate, ch, width, frames = w.getframerate(), w.getnchannels(), w.getsampwidth(), w.getnframes()
        raw = w.readframes(frames)
    if width == 2:
        x = np.frombuffer(raw, dtype="<i2").astype(np.float64) / 32768
    elif width == 4:
        x = np.frombuffer(raw, dtype="<f4").astype(np.float64)
    else:
        raise SystemExit(f"unsupported sample width {width}")
    return x.reshape(-1, ch).mean(axis=1), rate


def main(argv=None) -> int:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("reference")
    p.add_argument("candidate")
    p.add_argument("--window", type=float, default=4.0)
    p.add_argument("--max-lag-ms", type=float, default=100.0)
    args = p.parse_args(argv)
    ref, r1 = read_wav_mono(args.reference)
    cand, r2 = read_wav_mono(args.candidate)
    if r1 != r2:
        raise SystemExit(f"sample rates differ: {r1} vs {r2}")
    res = measure(ref, cand, r1, args.window, args.max_lag_ms)
    for k in ("start", "end"):
        m = res[k]
        print(f"{k:5s} @ {m['window_start_s']:.2f}s: {m['offset_ms']:+.3f} ms  r={m['correlation']:.3f}"
              + ("" if m["reliable"] else "  (UNRELIABLE: low correlation or at search limit)"))
    print(f"drift: {res['drift_ms']:+.3f} ms")
    return 0


if __name__ == "__main__":
    sys.exit(main())
