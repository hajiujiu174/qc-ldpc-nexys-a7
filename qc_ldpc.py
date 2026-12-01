"""IEEE 802.11 (648, 324) encoder and layered normalized Min-Sum reference."""

from dataclasses import dataclass
from functools import cache
from pathlib import Path

import numpy as np

N, K, Z = 648, 324, 27
LLR_SCALE = 2.0
BASE = np.loadtxt(Path(__file__).with_name("ieee80211_648_r12.txt"), dtype=np.int16)
if BASE.shape != (12, 24) or np.any((BASE < -1) | (BASE >= Z)):
    raise ValueError("Invalid IEEE 802.11 base matrix")

# Each layer is indexed [edge in ascending column order, lifted check row].
LAYERS = tuple(
    np.array([col * Z + (np.arange(Z) + shift) % Z
              for col, shift in enumerate(row) if shift >= 0])
    for row in BASE
)


@cache
def parity_check_matrix():
    """Expand with right-rotated identity blocks for the encoder and self-checks."""
    identity = np.eye(Z, dtype=np.uint8)
    zeros = np.zeros_like(identity)
    return np.block([[zeros if shift < 0 else np.roll(identity, int(shift), axis=1)
                      for shift in row] for row in BASE])


@cache
def parity_generator():
    """Reduce [H_parity | H_info] to [I | P] over GF(2)."""
    h = parity_check_matrix()
    work = np.concatenate((h[:, K:], h[:, :K]), axis=1)
    for col in range(K):
        candidates = np.flatnonzero(work[col:, col])
        if not candidates.size:
            raise ValueError("Singular parity submatrix")
        pivot = col + candidates[0]
        work[[col, pivot]] = work[[pivot, col]]
        mask = work[:, col] != 0
        mask[col] = False
        work[mask] ^= work[col]
    return work[:, K:]


def encode(info):
    values = np.asarray(info)
    if values.shape != (K,) or np.any((values != 0) & (values != 1)):
        raise ValueError(f"Expected {K} information bits")
    bits = values.astype(np.uint8)
    word = np.concatenate((bits, (parity_generator() @ bits) & 1))
    if np.any((parity_check_matrix() @ word) & 1):
        raise RuntimeError("Encoder produced a nonzero syndrome")
    return word


def syndrome(bits):
    return np.concatenate([np.bitwise_xor.reduce(bits[index], axis=0) for index in LAYERS])


def channel(word, ebn0_db, noise):
    """noise contains unit-variance Gaussian samples. Returns y and raw LLR."""
    variance = 1 / (2 * (K / N) * 10 ** (ebn0_db / 10))
    y = 1.0 - 2.0 * word + np.sqrt(variance) * noise
    return y, 2.0 * y / variance


def quantize(llr, width=6):
    if width not in (5, 6, 8):
        raise ValueError("LLR width must be 5, 6 or 8")
    limit = (1 << (width - 1)) - 1
    scaled = np.asarray(llr) * LLR_SCALE
    rounded = np.copysign(np.floor(np.abs(scaled) + 0.5), scaled)
    return np.clip(rounded, -limit, limit).astype(np.int16)


@dataclass
class DecodeResult:
    bits: np.ndarray
    converged: bool
    iterations: int


def decode(llr, max_iter=10, *, width=6, early_stop=True):
    """width=None uses floating point. Fixed-point input is already quantized."""
    if not 1 <= max_iter <= 255 or width not in (None, 5, 6, 8):
        raise ValueError("Invalid iteration limit or LLR width")
    llr = np.asarray(llr)
    if llr.shape != (N,) or not np.all(np.isfinite(llr)):
        raise ValueError(f"Expected {N} finite LLRs")

    if width is None:
        app = llr.astype(np.float64)
    else:
        edge_limit = (1 << (width - 1)) - 1
        app_limit = (1 << (width + 1)) - 1
        if np.any(llr != np.trunc(llr)):
            raise ValueError("Fixed-point decoding expects integer LLRs")
        app = np.clip(llr, -edge_limit, edge_limit).astype(np.int16)

    messages = [np.zeros(index.shape, dtype=app.dtype) for index in LAYERS]
    for iteration in range(1, max_iter + 1):
        for layer, index in enumerate(LAYERS):
            extrinsic = app[index] - messages[layer]
            magnitudes = np.abs(extrinsic)
            first = np.argmin(magnitudes, axis=0)
            minimum = np.partition(magnitudes, 1, axis=0)[:2]
            excluded = np.where(np.arange(index.shape[0])[:, None] == first,
                                minimum[1], minimum[0])
            negative = extrinsic < 0
            output_negative = np.logical_xor.reduce(negative, axis=0) ^ negative
            if width is None:
                magnitude = excluded * 0.75
            else:
                magnitude = np.minimum((3 * excluded + 2) // 4, edge_limit)
            new_message = np.where(output_negative, -magnitude, magnitude)
            messages[layer] = new_message
            updated = extrinsic + new_message
            app[index] = updated if width is None else np.clip(updated, -app_limit, app_limit)

        bits = (app < 0).astype(np.uint8)
        converged = not bool(np.any(syndrome(bits)))
        if early_stop and converged:
            break
    return DecodeResult(bits, converged, iteration)
