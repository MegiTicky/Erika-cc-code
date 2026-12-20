"""Compare a ComputerCraft bomb trace to its frozen release prediction."""

import argparse
import csv
import math
from pathlib import Path


def position(row):
    return tuple(float(row[k]) for k in ("x", "y", "z"))


def interpolate(points, key, value):
    for a, b in zip(points, points[1:]):
        start, end = a[key], b[key]
        if start <= value <= end and start < end:
            fraction = (value - start) / (end - start)
            return tuple(x + fraction * (y - x) for x, y in zip(a, b))
    return None


def compare(path):
    with path.open(encoding="utf-8", newline="") as stream:
        rows = list(csv.DictReader(stream))
    releases = [r for r in rows if r["event"] == "release"]
    if len(releases) != 1:
        raise ValueError("Expected one release. Check the paired flight log.")
    release = releases[0]
    # Store negative Y so descending segments are ordered by increasing depth.
    predicted = [(float(r["predicted_tick"]) / 20, x, -y, z)
                 for r in rows if r["event"] in ("prediction", "prediction_hit")
                 for x, y, z in [position(r)]]
    if len(predicted) < 2 or not any(r["event"] == "prediction_hit" for r in rows):
        raise ValueError("Incomplete prediction. Inspect the raw recorder CSV.")
    observations = [r for r in rows if r["event"] == "observation"]
    if any(r["status"] == "ambiguous" for r in observations):
        raise ValueError("Competing bomb contacts. Repeat with one Small Bomb in range.")
    samples = [r for r in observations if r["status"] in ("tracked", "anonymous_candidate")]
    if not samples:
        raise ValueError("No isolated bomb samples. Check baseline and scan statuses in the CSV.")
    if any(r["status"] == "anonymous_candidate" for r in samples):
        print("Anonymous radar contact. Comparison assumes a single Small Bomb in range.")
    _, x, _, z = predicted[-1]
    dx, dz = x - predicted[0][1], z - predicted[0][3]
    distance = math.hypot(dx, dz)
    if not distance:
        raise ValueError("Vertical path has no horizontal direction.")
    ux, uz = dx / distance, dz / distance
    target_x, target_z = float(release["target_x"]), float(release["target_z"])
    print(f"Predicted miss {math.hypot(x-target_x,z-target_z):.2f} blocks, "
          f"along flight {(x-target_x)*ux+(z-target_z)*uz:+.2f} (negative = short)")
    print("Observed minus predicted, blocks. Equal-height comparison uses descending samples.")
    print(" UTC s  scan ms    obs Y    along    cross   UTC dY   UTC 3D")
    errors = []
    for sample in samples:
        start, end = (float(sample[k]) for k in ("scan_start_ms", "scan_end_ms"))
        elapsed = ((start+end)/2 - float(release["epoch_ms"])) / 1000
        try:
            x, y, z = position(sample)
        except (ValueError, TypeError):
            continue
        by_time = interpolate(predicted, 0, elapsed)
        by_y = interpolate(predicted, 2, -y)
        line = f"{elapsed:6.3f} {end-start:8.0f} {y:8.2f}"
        if by_y:
            dx, dz = x-by_y[1], z-by_y[3]
            along, cross = dx*ux+dz*uz, dz*ux-dx*uz
            errors.append((along, cross))
            line += f" {along:+8.2f} {cross:+8.2f}"
        else:
            line += "        -        -"
        if by_time:
            error = math.dist((x, -y, z), by_time[1:])
            line += f" {y+by_time[2]:+8.2f} {error:8.2f}"
        print(line)
    if not errors:
        raise ValueError("No samples overlap the predicted descent.")
    rms = math.sqrt(sum(a*a+b*b for a, b in errors) / len(errors))
    print(f"{len(errors)} matched samples. Horizontal RMS at equal Y {rms:.2f} blocks.")
    print(f"Last matched offset along {errors[-1][0]:+.2f}, cross {errors[-1][1]:+.2f}.")
    print("Radar loss alone does not establish impact. UTC assumes 20 game ticks per second.")
    return errors


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", type=Path)
    args = parser.parse_args()
    try:
        compare(args.trace)
    except (ValueError, KeyError, OSError, TypeError) as error:
        parser.exit(1, f"Comparison unavailable. {error}\n")
