"""Capture timed QC-LDPC benchmark batches and export results to CSV."""

import argparse
import csv
import json
import struct
import time
from datetime import datetime
from pathlib import Path

import serial

MAGIC = b"QCL1"
TAIL = b"END!"
PACKET_SIZE = 44
CLOCK_HZ = 100_000_000
INFO_BITS = 324
REPEATS = 32


def receive(port, batches, case_count, timeout):
    pending = bytearray()
    rounds = []
    current = []
    packet_log = bytearray()
    deadline = time.monotonic() + timeout
    while len(rounds) < batches and time.monotonic() < deadline:
        pending.extend(port.read(4096))
        while len(rounds) < batches:
            start = pending.find(MAGIC)
            if start < 0:
                del pending[:-3]
                break
            del pending[:start]
            if len(pending) < PACKET_SIZE:
                break
            if pending[PACKET_SIZE - 4:PACKET_SIZE] != TAIL:
                del pending[0]
                continue
            packet = bytes(pending[:PACKET_SIZE])
            del pending[:PACKET_SIZE]
            words = struct.unpack_from("<9I", packet, 4)
            index = words[0] & 0xffff
            if index == 0:
                current = []
            if index != len(current):
                current = []
                continue
            current.append((packet, words))
            if len(current) == case_count:
                rounds.append([words for _, words in current])
                packet_log.extend(b"".join(packet for packet, _ in current))
                current = []
    if len(rounds) != batches:
        raise TimeoutError(f"Received {len(rounds)} complete benchmark sweeps out of {batches}")
    return rounds, packet_log


def summarize(rounds, frames):
    for index, frame in enumerate(frames):
        measurements = [round_data[index] for round_data in rounds]
        if any(words != measurements[0] for words in measurements):
            raise ValueError(f"Repeated measurements of case {index} differ: {measurements}")
        spec, status, iterations, core, latency, spacing, batch, compute, write = measurements[0]
        count, case = spec >> 16, spec & 0xffff
        syndrome_failures, mismatches = status >> 16, status & 0xffff
        if case != frame["frame"] or count != REPEATS or mismatches:
            raise ValueError(f"Reference or frame-count mismatch for case {index}: {measurements[0]}")
        if (syndrome_failures != (0 if frame["converged"] else count) or
                iterations != count * frame["iterations"] or
                core != count * (frame["cycles"] + 216) or
                compute != count * frame["compute_cycles"] or
                write != count * frame["write_cycles"]):
            raise ValueError(f"Unexpected decoder counters for case {index}: {measurements[0]}")
        core_mean = core / count
        first_output = latency / count
        interval = spacing / (count - 1)
        if first_output < core_mean or interval < first_output or batch < spacing + first_output:
            raise ValueError(f"Inconsistent handshake timestamps for case {index}: {measurements[0]}")
        rate = INFO_BITS * CLOCK_HZ / interval / 1e6
        yield {
            "case": case,
            "name": frame["name"],
            "batches": len(rounds),
            "frames_per_batch": count,
            "frames_observed": count * len(rounds),
            "reference_mismatches": mismatches * len(rounds),
            "syndrome_failures": syndrome_failures * len(rounds),
            "iterations_per_frame": iterations / count,
            "core_cycles_per_frame": core_mean,
            "first_output_cycles": first_output,
            "frame_interval_cycles": interval,
            "frame_interval_us": 1e6 * interval / CLOCK_HZ,
            "first_to_last_start_cycles": spacing,
            "batch_first_start_to_final_output_cycles": batch,
            "compute_cycles_per_frame": compute / count,
            "write_cycles_per_frame": write / count,
            "core_mbps": INFO_BITS * CLOCK_HZ / core_mean / 1e6,
            "replay_mbps": rate,
            "correct_info_mbps": rate if frame["output_info_errors"] == 0 else 0.0,
        }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("port")
    parser.add_argument("--batches", type=int, default=3)
    parser.add_argument("--seconds", type=float, default=10)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.batches < 1 or args.seconds <= 0:
        parser.error("Positive batches and timeout are required")
    project = Path(__file__).resolve().parent.parent
    frames = json.loads((project / "vectors" / "frames.json").read_text(encoding="utf-8"))
    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    output = args.output or (project / "results" / f"throughput_board_{stamp}.csv")
    with serial.Serial(args.port, 115200, timeout=0.15) as port:
        port.reset_input_buffer()
        rounds, raw = receive(port, args.batches, len(frames), args.seconds)
    with output.with_suffix(".bin").open("xb") as stream:
        stream.write(raw)
    rows = list(summarize(rounds, frames))
    with output.open("x", newline="", encoding="utf-8") as stream:
        writer = csv.DictWriter(stream, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)
    for row in rows:
        print(f"{row['name']}: n={row['frames_observed']}, "
              f"core={row['core_cycles_per_frame']:.0f} clk, "
              f"period={row['frame_interval_cycles']:.0f} clk, "
              f"replay={row['replay_mbps']:.4f} Mbit/s, "
              f"syndrome_failed={row['syndrome_failures']}")
    print(output)


if __name__ == "__main__":
    main()
