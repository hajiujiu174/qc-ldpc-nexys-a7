"""Plot the measured software BER/FER and mark zero-error FER upper limits."""

import argparse
import csv
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv_file", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    with args.csv_file.open(encoding="utf-8", newline="") as stream:
        rows = list(csv.DictReader(stream))

    comparisons = [
        ("10 iterations max", [("float", "10", "Float"), ("5", "10", "5 bits"),
                               ("6", "10", "6 bits"), ("8", "10", "8 bits")]),
        ("6-bit LLR", [("6", str(limit), f"{limit} iterations max") for limit in (5, 10, 20)]),
    ]
    styles = [("#555555", "o", ":"), ("#CC5500", "s", "--"),
              ("#0072B2", "o", "-"), ("#24805F", "x", "-.")]
    figure, axes = plt.subplots(2, 2, figsize=(10.2, 7.2), layout="constrained", sharex=True)
    max_frames = max(int(row["frames"]) for row in rows)
    figure.suptitle(f"QC-LDPC (648, 324) software preview | up to {max_frames} frames per point")
    for column, (title, curves) in enumerate(comparisons):
        axes[0, column].set_title(title)
        for row_index, metric in enumerate(("ber", "fer")):
            ax = axes[row_index, column]
            for i, ((width, limit, label), (color, marker, line)) in enumerate(zip(curves, styles)):
                data = [row for row in rows if row["llr_bits"] == width and row["max_iter"] == limit]
                x = np.array([float(row["ebn0_db"]) for row in data])
                rates = np.array([float(row[metric]) for row in data])
                ax.semilogy(x, np.where(rates > 0, rates, np.nan), color=color, marker=marker,
                            linestyle=line, markersize=4, label=label)
                if metric == "fer":
                    zero = rates == 0
                    bounds = [float(row["fer_upper95_if_zero"]) for row in data if row["fer_upper95_if_zero"]]
                    offset = 0.045 * (i - (len(curves) - 1) / 2)
                    ax.scatter(x[zero] + offset, bounds, color=color, marker="v", s=32, facecolors="none")
            ax.set_ylabel(metric.upper())
            ax.grid(True, which="both", alpha=0.22)
            if row_index == 0:
                ax.legend(fontsize=8)
            else:
                ax.set_xlabel("Eb/N0 (dB)")
                ax.text(0.03, 0.05, "Open triangles: 95% FER upper bounds (offset for clarity)",
                        transform=ax.transAxes, fontsize=8)
    figure.savefig(args.output, dpi=160)


if __name__ == "__main__":
    main()
