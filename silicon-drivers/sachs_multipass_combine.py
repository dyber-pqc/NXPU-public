"""sachs_multipass_combine.py

Host-side stitcher for lever A: combine pass-A (pairs 0..31) and pass-B (pairs
32..54) outputs from run_sachs_battery.tcl into a single 55-bit recovered mask,
then score against the full 17-edge Sachs ground truth.

Inputs:
  --csv-dir   directory containing  A_A_<seed>.csv  and  A_B_<seed>.csv
  --seeds     comma-separated seeds, defaults to "C0FFEE12,DEADBEEF"
  --battery-log  optional path to battery_v1_2_1.log to harvest RESULT_LINEs
                  for the per-pass recovered masks (preferred over re-deriving
                  from CSV, since CSV only captures the conditional-pass tests
                  and not the k=0 starting mask)

Outputs:
  - prints per-seed and cross-seed summary
  - writes sachs_multipass_summary.csv with one row per seed
"""

import argparse, csv, os, re, sys
from collections import defaultdict


# ───── ground truth ──────────────────────────────────────────────────────────
TRUE_EDGES = [
    (0,1),(0,2),(0,3),(0,6),(0,7),
    (1,2),(1,3),(1,4),(1,5),(1,6),(1,7),
    (2,3),(3,4),(4,5),
    (8,9),(8,10),(9,10),
]
N_VARS = 11


def pair_idx(i: int, j: int) -> int:
    assert i < j
    return j * (j - 1) // 2 + i


FULL_TRUE_MASK = 0
for i, j in TRUE_EDGES:
    FULL_TRUE_MASK |= 1 << pair_idx(i, j)


# ───── log parser ─────────────────────────────────────────────────────────────
RESULT_RE = re.compile(
    r"RESULT_LINE\s+label=(\S+)\s+seed=0x([0-9A-Fa-f]+)\s+"
    r"passmask=0x([0-9A-Fa-f]+)\s+in_cap_gt_mask=0x([0-9A-Fa-f]+)\s+"
    r"tp=(\d+)\s+fp=(\d+)\s+fn=(\d+)\s+"
    r"precision=([\d.]+)\s+recall=([\d.]+)\s+f1=([\d.]+)\s+wall_s=([\d.]+)"
)


def parse_battery_log(path: str) -> dict:
    """Return {(label, seed_int): {passmask, in_cap_gt_mask, tp, fp, fn, ...}}."""
    out = {}
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            m = RESULT_RE.search(line)
            if not m:
                continue
            label = m.group(1)
            seed  = int(m.group(2), 16)
            out[(label, seed)] = dict(
                passmask       = int(m.group(3), 16),
                in_cap_gt_mask = int(m.group(4), 16),
                tp = int(m.group(5)),
                fp = int(m.group(6)),
                fn = int(m.group(7)),
                precision = float(m.group(8)),
                recall    = float(m.group(9)),
                f1        = float(m.group(10)),
                wall_s    = float(m.group(11)),
            )
    return out


# ───── scoring ────────────────────────────────────────────────────────────────
def score_mask(recovered: int, truth: int, n_pairs: int = 55) -> dict:
    tp = fp = fn = tn = 0
    for k in range(n_pairs):
        in_t = (truth >> k) & 1
        in_r = (recovered >> k) & 1
        if in_t and in_r: tp += 1
        elif (not in_t) and in_r: fp += 1
        elif in_t and (not in_r): fn += 1
        else: tn += 1
    prec = tp / (tp + fp) if (tp + fp) else 0.0
    rec  = tp / (tp + fn) if (tp + fn) else 0.0
    f1   = 2 * prec * rec / (prec + rec) if (prec + rec) else 0.0
    return dict(tp=tp, fp=fp, fn=fn, tn=tn, precision=prec, recall=rec, f1=f1)


def edges_in_mask(mask: int, n_pairs: int = 55) -> list:
    """Return list of (i, j) edges in mask."""
    out = []
    for j in range(1, N_VARS):
        for i in range(j):
            k = pair_idx(i, j)
            if k < n_pairs and (mask >> k) & 1:
                out.append((i, j))
    return out


# ───── main ───────────────────────────────────────────────────────────────────
def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--battery-log", required=True,
                    help="Path to battery_v1_2_1.log (xsdb stdout capture)")
    ap.add_argument("--csv-dir", default="artifacts/silicon-v1.2.1-battery",
                    help="(optional) location of per-stratum CSVs for reference")
    ap.add_argument("--seeds", default="C0FFEE12,DEADBEEF",
                    help="Comma-separated hex seeds")
    ap.add_argument("--summary-csv",
                    default="artifacts/silicon-v1.2.1-battery/sachs_multipass_summary.csv",
                    help="Where to write the per-seed summary CSV")
    args = ap.parse_args(argv)

    seeds = [int(s, 16) for s in args.seeds.split(",")]

    results = parse_battery_log(args.battery_log)
    if not results:
        print(f"ERROR: no RESULT_LINE rows found in {args.battery_log}", file=sys.stderr)
        return 1

    print(f"Loaded {len(results)} RESULT_LINE entries from {args.battery_log}")
    print(f"  labels seen: {sorted({lbl for lbl, _ in results.keys()})}")
    print()

    # Stitch A_A + A_B → full 55-bit mask per seed
    rows = []
    for seed in seeds:
        key_a = ("A_A", seed)
        key_b = ("A_B", seed)
        if key_a not in results or key_b not in results:
            print(f"  WARNING: missing A_A or A_B for seed 0x{seed:08X}, "
                  f"have: {[k for k in results if k[1]==seed]}")
            continue

        rA = results[key_a]
        rB = results[key_b]
        full_mask = (rA["passmask"] & ((1 << 32) - 1)) | (rB["passmask"] & ~((1 << 32) - 1))
        # passmask is already in ORIGINAL pair-index space (battery driver remaps
        # local-slot mask back to global before printing), so a simple OR works.
        full_mask = rA["passmask"] | rB["passmask"]

        sc = score_mask(full_mask, FULL_TRUE_MASK, n_pairs=55)
        wall = rA["wall_s"] + rB["wall_s"]

        print(f"── Multipass result for seed 0x{seed:08X} ─────────────────────────────")
        print(f"  Pass A mask: 0x{rA['passmask']:014x}  (pairs 0..31)")
        print(f"  Pass B mask: 0x{rB['passmask']:014x}  (pairs 32..54)")
        print(f"  Stitched:    0x{full_mask:014x}")
        print(f"  Truth:       0x{FULL_TRUE_MASK:014x}")
        print(f"  TP={sc['tp']}  FP={sc['fp']}  FN={sc['fn']}  TN={sc['tn']}")
        print(f"  Precision = {sc['precision']:.4f}")
        print(f"  Recall    = {sc['recall']:.4f}")
        print(f"  F1 full-GT= {sc['f1']:.4f}")
        print(f"  Wall total= {wall:.1f}s (passA={rA['wall_s']:.1f}s + passB={rB['wall_s']:.1f}s)")

        recovered = set(edges_in_mask(full_mask, 55))
        truth = set(TRUE_EDGES)
        missed = sorted(truth - recovered)
        extra  = sorted(recovered - truth)
        if missed:
            print(f"  Missed GT edges (FN): {missed}")
        else:
            print(f"  Missed GT edges (FN): none — recall = 1.000")
        if extra:
            print(f"  False positives:      {extra}")
        print()

        rows.append(dict(
            seed=f"0x{seed:08X}",
            pass_a_mask=f"0x{rA['passmask']:014x}",
            pass_b_mask=f"0x{rB['passmask']:014x}",
            full_mask=f"0x{full_mask:014x}",
            truth_mask=f"0x{FULL_TRUE_MASK:014x}",
            tp=sc["tp"], fp=sc["fp"], fn=sc["fn"], tn=sc["tn"],
            precision=f"{sc['precision']:.4f}",
            recall   =f"{sc['recall']:.4f}",
            f1       =f"{sc['f1']:.4f}",
            wall_s   =f"{wall:.1f}",
            n_missed =len(missed),
            n_extra  =len(extra),
        ))

    # cross-seed
    if len(rows) >= 2:
        avg_f1 = sum(float(r["f1"]) for r in rows) / len(rows)
        avg_p  = sum(float(r["precision"]) for r in rows) / len(rows)
        avg_r  = sum(float(r["recall"])    for r in rows) / len(rows)
        print(f"── Cross-seed mean ({len(rows)} seeds) ─────────────────────────────────")
        print(f"  Mean precision = {avg_p:.4f}")
        print(f"  Mean recall    = {avg_r:.4f}")
        print(f"  Mean F1 (full GT, 55 pairs) = {avg_f1:.4f}")
        print()

    # write summary
    os.makedirs(os.path.dirname(args.summary_csv), exist_ok=True)
    with open(args.summary_csv, "w", newline="", encoding="utf-8") as f:
        if rows:
            w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
            w.writeheader()
            w.writerows(rows)
    print(f"Wrote {args.summary_csv}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
