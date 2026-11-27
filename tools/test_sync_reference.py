"""Synthetic checks of the sync-measurement method (algorithm only, not the Swift app).

Run:  python -m unittest discover -s tools -p "test_*.py"
"""
import math
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(__file__))
from sync_reference import estimate_offset, is_reliable, measure  # noqa: E402

RATE = 48_000


def drum_like(duration_s=8.0, seed=1):
    """Irregular decaying noise bursts (kick/snare-like transients) plus quiet ghost notes."""
    rng = np.random.default_rng(seed)
    x = np.zeros(int(duration_s * RATE))
    t = 0.2
    while t < duration_s - 0.2:
        start = int(t * RATE)
        length = int(rng.uniform(0.02, 0.15) * RATE)
        amp = rng.choice([0.9, 0.5, 0.08])  # loud, medium, ghost note
        env = np.exp(-np.arange(length) / (length / 5))
        seg = amp * env * rng.standard_normal(length)
        x[start:start + length] += seg[: max(0, min(length, x.size - start))]
        t += rng.uniform(0.09, 0.4)  # includes fast doubles
    return x


def shift(x, samples):
    y = np.zeros_like(x)
    if samples >= 0:
        y[samples:] = x[: x.size - samples]
    else:
        y[:samples] = x[-samples:]
    return y


def biquad_peaking(x, f0, gain_db, q=1.0):
    """RBJ cookbook peaking EQ (a causal IIR, like the app's EQ)."""
    a_lin = 10 ** (gain_db / 40)
    w0 = 2 * math.pi * f0 / RATE
    alpha = math.sin(w0) / (2 * q)
    b = [1 + alpha * a_lin, -2 * math.cos(w0), 1 - alpha * a_lin]
    a = [1 + alpha / a_lin, -2 * math.cos(w0), 1 - alpha / a_lin]
    b = [v / a[0] for v in b]
    a = [v / a[0] for v in a]
    y = np.zeros_like(x)
    x1 = x2 = y1 = y2 = 0.0
    for i, xi in enumerate(x):
        yi = b[0] * xi + b[1] * x1 + b[2] * x2 - a[1] * y1 - a[2] * y2
        x2, x1, y2, y1 = x1, xi, y1, yi
        y[i] = yi
    return y


def simple_reverb(x, wet=0.2, seed=3):
    rng = np.random.default_rng(seed)
    n = int(0.4 * RATE)
    ir = rng.standard_normal(n) * np.exp(-np.arange(n) / (0.08 * RATE)) * 0.05
    ir[: int(0.01 * RATE)] = 0  # pre-delay; direct path stays dominant
    wet_sig = np.convolve(x, ir)[: x.size]
    return (1 - wet) * x + wet * wet_sig


class EstimateOffsetTests(unittest.TestCase):
    def test_known_integer_shifts(self):
        x = drum_like(3.0)
        for s in (-240, -17, 0, 5, 96, 1200):
            lag, corr, limit = estimate_offset(x, shift(x, s), 1500)
            self.assertAlmostEqual(lag, s, delta=0.05, msg=f"shift {s}")
            self.assertGreater(corr, 0.99)
            self.assertFalse(limit)

    def test_processed_copy_keeps_zero_offset(self):
        """EQ + reverb change the sound; the measured offset must stay ~0 (method bias check)."""
        x = drum_like(3.0)
        y = simple_reverb(biquad_peaking(biquad_peaking(x, 100, 4), 3000, 3))
        lag, corr, limit = estimate_offset(x, y, 1500)
        self.assertLess(abs(lag), 1.0, f"bias {lag} samples")
        self.assertGreater(corr, 0.5)
        self.assertFalse(limit)

    def test_processing_plus_latency_is_measured(self):
        x = drum_like(3.0)
        y = shift(simple_reverb(biquad_peaking(x, 500, -3)), 64)
        lag, _, _ = estimate_offset(x, y, 1500)
        self.assertAlmostEqual(lag, 64, delta=1.0)

    def test_out_of_range_shift_is_flagged_unreliable(self):
        """Observed: a shift beyond the search range can give a false peak *inside* the range
        (not at its edge), so the edge flag alone is not enough. The near-zero correlation is
        what exposes it."""
        x = drum_like(3.0)
        lag, corr, limit = estimate_offset(x, shift(x, 3000), 1000)
        self.assertFalse(is_reliable(corr, limit), f"false peak at {lag} with r={corr}")
        lag, corr, limit = estimate_offset(x, shift(x, 300), 1000)
        self.assertTrue(is_reliable(corr, limit))


class MeasureTests(unittest.TestCase):
    def test_constant_offset_has_no_drift(self):
        x = drum_like(10.0)
        res = measure(x, shift(x, 96), RATE, window_s=3, max_lag_ms=30)  # 2 ms late throughout
        self.assertAlmostEqual(res["start"]["offset_ms"], 2.0, delta=0.02)
        self.assertAlmostEqual(res["end"]["offset_ms"], 2.0, delta=0.02)
        self.assertAlmostEqual(res["drift_ms"], 0.0, delta=0.02)

    def test_drift_is_detected(self):
        """Candidate resampled 100 ppm slow: ~1 ms drift over 10 s should appear as end - start."""
        x = drum_like(10.0)
        t = np.arange(x.size)
        y = np.interp(t / (1 + 100e-6), t, x)
        res = measure(x, y, RATE, window_s=3, max_lag_ms=30)
        expected = (res["end"]["window_start_s"] - res["start"]["window_start_s"]) * 100e-6 * 1000
        self.assertAlmostEqual(res["drift_ms"], expected, delta=0.1)
        self.assertGreater(res["drift_ms"], 0.5)


if __name__ == "__main__":
    unittest.main()
