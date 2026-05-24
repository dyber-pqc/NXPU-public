# NXPU — Neurosymbolic Processing Unit

**A silicon-validated inference chip for regulated AI** — deductive logic and causal discovery directly in hardware. Every answer carries a proof. When evidence is missing, the chip refuses to guess.

> NXPU is built by [Dyber, Inc.](https://nxpu.ai) From clinical decision support to financial-compliance screening to formal mathematical proof, the chip runs the same engine: a deterministic inference loop with audit trail attached to every output. **It cannot hallucinate, because it does not pattern-match — it derives.**

---

## What this repository contains

This is the **public companion repo** to NXPU. It hosts the materials that are useful to readers without giving away implementation IP:

| Folder | What's inside |
|---|---|
| `docs/` | Whitepaper (HTML + Markdown), Sachs benchmark status report, v1.2.1 silicon report card, Math Sprint 2 report |
| `reports/silicon-v1.2.1-battery/` | Raw silicon-run artifacts: full battery log from physical xczu7ev + cross-seed F1 summary CSV |
| `silicon-drivers/` | xsdb Tcl drivers that run the Sachs causal-discovery battery against a programmed ZCU104, plus the Python multi-pass stitcher |

The chip RTL, the NXLang compiler, the VS Code extension source, and the proof-engine Python live in a separate private repository; what's here is enough to **understand**, **reproduce silicon measurements from a ZCU104 with our published bitstream**, and **cite**.

---

## Headline silicon results

| Result | Number | Source |
|---|---|---|
| Sachs k=1 causal benchmark on physical xczu7ev | **F1 = 0.800 / 0.778** cross-seed, recall = 1.000 | [SACHS_REPORT.md](docs/SACHS_REPORT.md) |
| v1.2.1 driver battery (4 levers × 2 seeds) | **F1 = 0.824 best in-cap** (D-strict threshold); full-canonical F1 = 0.791 with recall = 1.000 over all 17 ground-truth edges | [SACHS_v1_2_1_REPORT_CARD.md](docs/SACHS_v1_2_1_REPORT_CARD.md) |
| Silicon testbenches | **46 / 46 PASS** at 100 MHz on Xilinx xczu7ev (ZCU104) | [Whitepaper](docs/NXPU_Whitepaper.md) |
| Timing slack | WNS +15.730 ns (silicon-v1.2-dram-fix tag) | [SACHS_REPORT.md](docs/SACHS_REPORT.md) |
| Formal proof capability (software stack) | **33 named classical theorems** verified end-to-end from minimal axiom sets; 137/137 tests passing | [MATH_SPRINT_2_REPORT.md](docs/MATH_SPRINT_2_REPORT.md) |

Independent reviewers can replay the silicon Sachs battery on their own ZCU104 using the drivers in `silicon-drivers/` against the publicly published bitstream (see whitepaper for the GitHub release tag).

---

## How NXPU differs from LLMs and from databases

**vs LLMs** — An LLM produces text that is *statistically likely* under its training distribution. NXPU runs a deterministic inference loop — CAM match, rule fire, confidence propagate, proof emit — until fixed point. When the rules don't cover the question, the chip does **not** generate plausible-sounding text. It returns "I don't know." No training corpus exists, so behavior is reproducible bit-exact across decades.

**vs databases** — A database returns facts that are **stored**. NXPU returns facts that are **derived**. Encode rules as `.nx` source; the chip composes them to surface new facts that follow logically — recursive rule chains, conditional independence on streaming data, structural causal discovery, inductive rule discovery from labeled examples. All in hardware at ~520 ns per rule fire.

The whitepaper covers the full architectural picture: [`docs/NXPU_Whitepaper.md`](docs/NXPU_Whitepaper.md).

---

## Sprint summary — what's been shipped

| Phase | Result |
|---|---|
| Phase A–E (Dec 2025 – May 2026) | Five reasoning modes silicon-validated: deductive, symbolic-numerical, probabilistic, inductive, causal |
| **silicon-v1.0-bram** (May 11) | BRAM-backed working memory; 256 KiB on-chip |
| **silicon-v1.1-mig** (May 11) | Real 4 GB DDR4 cold tier via Xilinx MIG IP |
| **silicon-v1.2-dram-fix** (May 23) | DRAM aliasing bug root-caused + fixed; Sachs Tier 3b closes at F1 = 0.800 cross-seed, recall = 1.000 |
| **v1.2.1 battery** (May 24) | Four-lever driver-side sweep; best in-cap F1 = 0.824 mean; full-canonical recall = 1.000 over all 17 GT edges |
| **Math Sprint 2** (May 24) | Software proof-engine stack: 33 classical theorems verified from axioms; FTA existence witness for n=12 |

The full SACHS benchmark history and root-cause analyses are in [`docs/SACHS_REPORT.md`](docs/SACHS_REPORT.md). The v1.2.1 driver-battery breakdown is in [`docs/SACHS_v1_2_1_REPORT_CARD.md`](docs/SACHS_v1_2_1_REPORT_CARD.md).

---

## Reproducing the silicon Sachs battery

If you have a ZCU104 and the published v38f bitstream (`silicon-v1.2-dram-fix` release tag):

```bash
# On the build host (Xilinx Vivado 2025.1 toolchain):
xsdb run_sachs_battery_all.tcl > battery.log 2>&1

# Stitch the multi-pass A_A + A_B results into a full-GT score:
python sachs_multipass_combine.py --battery-log battery.log \
                                  --seeds C0FFEE12,DEADBEEF
```

Output should match `reports/silicon-v1.2.1-battery/sachs_multipass_summary.csv` to bit-exact precision on both seeds. Wall-clock per full battery run: ~30 minutes (12 configurations × ~150 s each).

---

## Citing

If you use NXPU results in academic work, please cite the whitepaper:

```bibtex
@techreport{kleckner2026nxpu,
  author      = {Kleckner, Zachary},
  title       = {{NXPU}: A Silicon-Validated Neurosymbolic Processor with
                  Probabilistic Reasoning, Causal Discovery, Inductive Rule
                  Discovery, and Real-DDR4 Scale},
  institution = {Dyber, Inc.},
  year        = {2026},
  month       = {May},
  url         = {https://nxpu.ai}
}
```

---

## License

MIT. See [LICENSE](LICENSE). Public materials in this repo are free for academic
and commercial use with attribution. Source RTL, NXLang compiler, and proof-engine
Python remain under separate license terms — contact `nxpu@dyber.org` for
commercial deployment inquiries.

---

## Contact

- Website: [nxpu.ai](https://nxpu.ai)
- Technical briefings: `nxpu@dyber.org`
- Issues / questions about this repo: open a GitHub issue here.

— Dyber, Inc.
