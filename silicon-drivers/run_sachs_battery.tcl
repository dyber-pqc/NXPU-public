# run_sachs_battery.tcl
#
# Parameterized Sachs Tier 3b silicon driver for the v1.2.1 battery.
# Same RTL pipeline as run_sachs_full_cond_silicon.tcl, but every knob
# the battery wants to sweep is exposed as a global Tcl variable so a
# single script handles all 6 variants (D-strict, E1, E2, E3, A-passA, A-passB).
#
# Globals (all optional, sensible defaults shown):
#
#   ::TIER3B_SEED          0xC0FFEE12      RNG seed
#   ::TIER3B_THRESHOLD     0x14CD          chi-sq cutoff written to CMD_CI_TEST_THRESHOLD
#   ::TIER3B_COND_I        0               conditioner var-A (var index 0..10)
#   ::TIER3B_COND_J        1               conditioner var-B
#   ::TIER3B_PAIR_OFFSET   0               original pair-index = offset + slot, 0 for passA, 32 for passB
#   ::TIER3B_N_PAIRS       32              # marginal pair slots to scan on this pass
#   ::TIER3B_LABEL         "baseline"      tag used in AUDIT print + CSV filename
#   ::TIER3B_CSV_DIR       "D:/nxpu-ai/artifacts/silicon-v1.2.1-battery"
#
# Output: per-stratum CSV at $CSV_DIR/${LABEL}_${SEED}.csv, plus AUDIT block
# on stdout with TP/FP/FN over the IN-CAP ground truth for this pass.
#
# Multi-pass (lever A) host-side stitching is done by sachs_multipass_combine.py
# after both passA and passB CSVs land.

# ============================================================================
# xsdb mrd-helper procs (mrd returns "ADDR: VALUE" — we want just VALUE int)
# ============================================================================
if {[info procs reg_value] eq ""} {
    proc reg_value {raw} { return [expr 0x[string trim [lindex [split $raw :] end]]] }
}
if {[info procs mrd_hex] eq ""} {
    proc mrd_hex {addr}  { return [reg_value [mrd $addr 1]] }
}

# ============================================================================
# REGISTER MAP -- v38f
# ============================================================================
set REG_CMD              0x00
set REG_STATUS           0x04
set REG_DATA_LO          0x08
set REG_DATA_HI          0x0C
set REG_CD_EDGE_MASK     0x24

set CMD_BUCKET_ADD_FACT   0x22
set CMD_CI_TEST_CFG       0x16
set CMD_CI_TEST_THRESHOLD 0x17
set CMD_CI_TEST_MIN_SUP   0x18
set CMD_CI_TEST_START     0x19
set CMD_CD_PRED_BASE      0x1A
set CMD_CD_N_PAIRS        0x1B
set CMD_CD_START          0x1C
set CMD_STREAM_LOAD       0x25
set CMD_SET_CD_STREAM_EN  0x27
set CMD_CI_DBG_SELECT     0x30

set CD_DONE_SEEN_BIT       0x01000000
set DRAM_WR_DONE_BIT       0x10000000
set STREAMER_DONE_SEEN_BIT 0x40000000
set CI_DONE_SEEN_BIT       0x00200000
set CI_VERDICT_BIT         0x00400000
set INIT_CALIB_COMPLETE    0x80000000

# ============================================================================
# CONFIG -- defaults, override via ::TIER3B_*
# ============================================================================
if {![info exists ::TIER3B_SEED]}        { set ::TIER3B_SEED        0xC0FFEE12 }
if {![info exists ::TIER3B_THRESHOLD]}   { set ::TIER3B_THRESHOLD   0x14CD     }
if {![info exists ::TIER3B_COND_I]}      { set ::TIER3B_COND_I      0          }
if {![info exists ::TIER3B_COND_J]}      { set ::TIER3B_COND_J      1          }
if {![info exists ::TIER3B_PAIR_OFFSET]} { set ::TIER3B_PAIR_OFFSET 0          }
if {![info exists ::TIER3B_N_PAIRS]}     { set ::TIER3B_N_PAIRS     32         }
if {![info exists ::TIER3B_LABEL]}       { set ::TIER3B_LABEL       "baseline" }
if {![info exists ::TIER3B_CSV_DIR]}     { set ::TIER3B_CSV_DIR     "D:/nxpu-ai/artifacts/silicon-v1.2.1-battery" }

set N_RECORDS   853
set N_VARS      11
set N_STRATA    4
set PRED_BASE        0x00
set STRAT_PRED_BASE  0x40   ;# default; recomputed below if N_PAIRS != 32

# If we are running passB (PAIR_OFFSET > 0) the marginal slots run 0..N_PAIRS-1
# but cover ORIGINAL pair indices PAIR_OFFSET..PAIR_OFFSET+N_PAIRS-1.
# Strata then start right above the marginal region.
if {$::TIER3B_PAIR_OFFSET != 0 || $::TIER3B_N_PAIRS != 32} {
    set STRAT_PRED_BASE [expr {$::TIER3B_N_PAIRS}]
}

proc pair_idx {i j} { return [expr {$j*($j-1)/2 + $i}] }

# Ground-truth Sachs edges over the FULL 11-protein DAG
set TRUE_EDGES { {0 1} {0 2} {0 3} {0 6} {0 7}
                 {1 2} {1 3} {1 4} {1 5} {1 6} {1 7}
                 {2 3} {3 4} {4 5}
                 {8 9} {8 10} {9 10} }

# Full 55-bit mask (used for full-GT scoring; in-cap scoring masks to this pass)
set FULL_TRUE_MASK 0
foreach e $TRUE_EDGES {
    set i [lindex $e 0]; set j [lindex $e 1]
    set FULL_TRUE_MASK [expr {$FULL_TRUE_MASK | (1 << [pair_idx $i $j])}]
}

# Generate the conditioning-pair list. Two rules:
#   1. (i,j) must NOT involve COND_I or COND_J
#   2. PASS A (component-1 mode, PAIR_OFFSET=0): restrict to vars 0..7 so
#      stratum buckets fit in pred space 64..127 (avoids DRAM alias).
#      For pass B (PAIR_OFFSET=32, covers vars touching 8,9,10), allow
#      cross-component cond pairs since strata move down to preds 23..82.
#   3. restricted to ORIGINAL pair indices in [PAIR_OFFSET, PAIR_OFFSET+N_PAIRS)
set COND_PAIRS [list]
set COND_PAIR_VARS [list]
# Component-1 restriction only when we're in default pass-A layout
set restrict_comp1 [expr {$::TIER3B_PAIR_OFFSET == 0 && $::TIER3B_N_PAIRS == 32}]
set jmax $N_VARS
if {$restrict_comp1} { set jmax 8 }
for {set j 1} {$j < $jmax} {incr j} {
    set ihi $j
    if {$restrict_comp1 && $ihi > 8} { set ihi 8 }
    for {set i 0} {$i < $ihi} {incr i} {
        if {$i == $::TIER3B_COND_I || $i == $::TIER3B_COND_J} continue
        if {$j == $::TIER3B_COND_I || $j == $::TIER3B_COND_J} continue
        set k [pair_idx $i $j]
        if {$k < $::TIER3B_PAIR_OFFSET} continue
        if {$k >= $::TIER3B_PAIR_OFFSET + $::TIER3B_N_PAIRS} continue
        lappend COND_PAIRS $k
        lappend COND_PAIR_VARS [list $i $j]
    }
}
set N_COND_PAIRS [llength $COND_PAIRS]
# Safety: stratum_pred range must end within addressable pred space (0..127)
set max_strat_pred [expr {$STRAT_PRED_BASE + $N_COND_PAIRS * 4 - 1}]
if {$max_strat_pred > 127} {
    puts "ERROR: stratum_pred max = $max_strat_pred > 127 (aliases marginal buckets!)"
    puts "  N_COND_PAIRS=$N_COND_PAIRS  STRAT_PRED_BASE=$STRAT_PRED_BASE"
    exit 1
}

# Original-pair -> local pass slot
proc local_slot {orig_pair} {
    return [expr {$orig_pair - $::TIER3B_PAIR_OFFSET}]
}

# ----- deterministic noisy-OR sampler (same as run_sachs_full_cond_silicon.tcl)
puts "  RNG seed = [format 0x%08X $::TIER3B_SEED]"
expr {srand($::TIER3B_SEED)}
proc rnd_byte {} { return [expr {int(rand() * 256)}] }
proc noisy {parent_active} {
    set r [rnd_byte]
    if {$parent_active} { return [expr {$r < 230 ? 1 : 0}] } \
    else                { return [expr {$r < 26  ? 1 : 0}] }
}

# ----- helpers ---------------------------------------------------------------
proc bucket_add_fact {pred a0 a1 a2} {
    set lo [expr {(($a1 & 0xFFFF) << 16) | ($a0 & 0xFFFF)}]
    set hi [expr {(($pred & 0xFF) << 16) | ($a2 & 0xFFFF)}]
    mwr 0x08 $lo
    mwr 0x0C $hi
    set cmd [expr {(($pred & 0xFF) << 8) | 0x22}]
    mwr 0x00 $cmd
    for {set i 0} {$i < 200} {incr i} {
        set status [mrd_hex 0x04]
        if {[expr {$status & 0x10000000}]} { return }
    }
    puts "WARNING: DRAM_WR_DONE not seen for pred $pred"
}

proc stream_and_ci {pred} {
    set cmd [expr {(($pred & 0xFF) << 8) | 0x25}]
    mwr 0x00 $cmd
    for {set i 0} {$i < 5000} {incr i} {
        set status [mrd_hex 0x04]
        if {[expr {$status & 0x40000000}]} { break }
    }
    set cfg_cmd [expr {(2 << 18) | (1 << 16) | (($pred & 0xFF) << 8) | 0x16}]
    mwr 0x00 $cfg_cmd
    mwr 0x00 [expr {($::TIER3B_THRESHOLD << 8) | 0x17}]
    mwr 0x00 [expr {(0x0005 << 8) | 0x18}]
    mwr 0x00 0x19
    for {set i 0} {$i < 500} {incr i} {
        set status [mrd_hex 0x04]
        if {[expr {$status & 0x00200000}]} {
            return [expr {($status & 0x00400000) ? 1 : 0}]
        }
    }
    puts "WARNING: CI test never reported done for pred $pred"
    return 0
}

proc dump_ci_dbg {} {
    set vals {}
    for {set sel 0} {$sel < 9} {incr sel} {
        mwr 0x00 [expr {($sel << 8) | 0x30}]
        set raw [mrd_hex 0x00]
        lappend vals [expr {$raw & 0xFFFF}]
    }
    return $vals
}

# ============================================================================
# MAIN
# ============================================================================
puts ""
puts "============================================================"
puts "SACHS BATTERY RUN -- $::TIER3B_LABEL"
puts "============================================================"
puts "  Records:        $N_RECORDS  Vars: $N_VARS"
puts "  Pair offset:    $::TIER3B_PAIR_OFFSET  (covers original pairs $::TIER3B_PAIR_OFFSET..[expr {$::TIER3B_PAIR_OFFSET + $::TIER3B_N_PAIRS - 1}])"
puts "  Pair slots:     $::TIER3B_N_PAIRS  (physical preds 0..[expr {$::TIER3B_N_PAIRS - 1}])"
puts "  Conditioner:    vars ($::TIER3B_COND_I, $::TIER3B_COND_J)"
puts "  Cond pairs:     $N_COND_PAIRS (strata at preds $STRAT_PRED_BASE..[expr {$STRAT_PRED_BASE + $N_COND_PAIRS * 4 - 1}])"
puts "  CI threshold:   [format 0x%04X $::TIER3B_THRESHOLD]"
puts ""

# ---- 1. AXI sanity ----------------------------------------------------------
puts "\[step 1\] AXI sanity probe"
set sanity [mrd_hex 0x04]
if {$sanity == 0xFFFFFFFF} { puts "ERROR: chip not responding"; exit 1 }
mwr 0x08 0xDEADBEEF
set probe [mrd_hex 0x04]
if {$probe == 0xFFFFFFFF} { puts "ERROR: AXI bus dropped"; exit 1 }
puts "  OK: status pre=0x[format %08x $sanity] post=0x[format %08x $probe]"

# ---- 2. stage records -------------------------------------------------------
puts ""
puts "\[step 2\] staging $N_RECORDS records..."
set t_start [clock milliseconds]
for {set rec 0} {$rec < $N_RECORDS} {incr rec} {
    set v(0) [expr {[rnd_byte] & 1}]
    set v(1) [noisy $v(0)]
    set v(2) [noisy [expr {$v(0) | $v(1)}]]
    set v(3) [noisy [expr {$v(0) | $v(1) | $v(2)}]]
    set v(4) [noisy [expr {$v(1) | $v(3)}]]
    set v(5) [noisy [expr {$v(1) | $v(4)}]]
    set v(6) [noisy [expr {$v(0) | $v(1)}]]
    set v(7) [noisy [expr {$v(0) | $v(1)}]]
    set v(8) [expr {[rnd_byte] & 1}]
    set v(10) [noisy $v(8)]
    set v(9) [noisy [expr {$v(8) | $v(10)}]]

    # marginal pair facts -- only stage pairs in our slice
    for {set j 1} {$j < $N_VARS} {incr j} {
        for {set i 0} {$i < $j} {incr i} {
            set k [pair_idx $i $j]
            if {$k < $::TIER3B_PAIR_OFFSET} continue
            if {$k >= $::TIER3B_PAIR_OFFSET + $::TIER3B_N_PAIRS} continue
            set slot [expr {$k - $::TIER3B_PAIR_OFFSET}]
            bucket_add_fact [expr {$PRED_BASE + $slot}] $rec $v($i) $v($j)
        }
    }

    # stratum index based on chosen conditioner (var indices COND_I, COND_J)
    set s [expr {(($v($::TIER3B_COND_I) & 1) << 1) | ($v($::TIER3B_COND_J) & 1)}]
    for {set c 0} {$c < $N_COND_PAIRS} {incr c} {
        set k [lindex $COND_PAIRS $c]
        set vpair [lindex $COND_PAIR_VARS $c]
        set ii [lindex $vpair 0]; set jj [lindex $vpair 1]
        set stratum_pred [expr {$STRAT_PRED_BASE + $c * 4 + $s}]
        bucket_add_fact $stratum_pred $rec $v($ii) $v($jj)
    }

    if {(($rec + 1) % 100) == 0} {
        set elapsed [expr {([clock milliseconds] - $t_start) / 1000.0}]
        puts "    staged record $rec / $N_RECORDS  (${elapsed}s)"
    }
}
set t_stage [expr {([clock milliseconds] - $t_start) / 1000.0}]
puts "  stage complete in ${t_stage}s"

# ---- 3. PC k=0 skeleton -----------------------------------------------------
puts ""
puts "\[step 3\] PC k=0 skeleton..."
mwr 0x00 0x00000127
mwr 0x00 [expr {($::TIER3B_THRESHOLD << 8) | 0x17}]
mwr 0x00 [expr {($PRED_BASE << 8) | 0x1A}]
mwr 0x00 [expr {($::TIER3B_N_PAIRS << 8) | 0x1B}]
after 50
set t0 [clock milliseconds]
mwr 0x00 0x1C
for {set i 0} {$i < 20000} {incr i} {
    set status [mrd_hex 0x04]
    if {[expr {$status & 0x01000000}]} { break }
    after 5
}
set t_pc [expr {([clock milliseconds] - $t0) / 1000.0}]
set mask_k0_local [mrd_hex 0x24]
puts "  k=0 local-slot mask = 0x[format %08x $mask_k0_local]  (${t_pc}s)"

# Re-map local-slot mask back to original 55-bit pair-index space
set mask_k0_global 0
for {set slot 0} {$slot < $::TIER3B_N_PAIRS} {incr slot} {
    if {($mask_k0_local >> $slot) & 1} {
        set orig [expr {$::TIER3B_PAIR_OFFSET + $slot}]
        set mask_k0_global [expr {$mask_k0_global | (1 << $orig)}]
    }
}
puts "  k=0 global-pair mask = 0x[format %016lx $mask_k0_global]"

# ---- 4. conditional pass ----------------------------------------------------
puts ""
puts "\[step 4\] conditional CI pass: condition on vars ($::TIER3B_COND_I, $::TIER3B_COND_J)..."

file mkdir $::TIER3B_CSV_DIR
set csv_path [format "%s/%s_%08X.csv" $::TIER3B_CSV_DIR $::TIER3B_LABEL $::TIER3B_SEED]
set csv_fh [open $csv_path w]
puts $csv_fh "seed,label,cond_pair_c,orig_pair_k,stratum_s,strat_pred,verdict,total,n_x0,n_x1,n_y0,n_y1,n_00,n_01,n_10,n_11"

set mask_final_global $mask_k0_global
set n_dropped 0
set t_cond_start [clock milliseconds]
for {set c 0} {$c < $N_COND_PAIRS} {incr c} {
    set k [lindex $COND_PAIRS $c]
    if {!(($mask_k0_global >> $k) & 1)} { continue }
    set any_dep 0
    for {set s 0} {$s < $N_STRATA} {incr s} {
        set strat_pred [expr {$STRAT_PRED_BASE + $c * 4 + $s}]
        set verdict [stream_and_ci $strat_pred]
        set counts [dump_ci_dbg]
        puts $csv_fh [format "0x%08X,%s,%d,%d,%d,%d,%d,%s" \
            $::TIER3B_SEED $::TIER3B_LABEL $c $k $s $strat_pred $verdict [join $counts ","]]
        if {$verdict} { set any_dep 1 }
    }
    if {!$any_dep} {
        set mask_final_global [expr {$mask_final_global & ~(1 << $k)}]
        incr n_dropped
    }
}
close $csv_fh
set t_cond [expr {([clock milliseconds] - $t_cond_start) / 1000.0}]
puts "  dropped $n_dropped edges (${t_cond}s)"
puts "  k=1 global mask = 0x[format %016lx $mask_final_global]"
puts "  CSV: $csv_path"

# ---- 5. score (IN-CAP this pass only; host-side multipass merges across passes)
# In-cap GT = true edges whose original pair index falls in this pass's slice
set true_mask_in_cap 0
foreach e $TRUE_EDGES {
    set i [lindex $e 0]; set j [lindex $e 1]
    set k [pair_idx $i $j]
    if {$k >= $::TIER3B_PAIR_OFFSET && $k < $::TIER3B_PAIR_OFFSET + $::TIER3B_N_PAIRS} {
        set true_mask_in_cap [expr {$true_mask_in_cap | (1 << $k)}]
    }
}

set tp 0; set fp 0; set fn 0
for {set k $::TIER3B_PAIR_OFFSET} {$k < $::TIER3B_PAIR_OFFSET + $::TIER3B_N_PAIRS} {incr k} {
    set in_true  [expr {($true_mask_in_cap   >> $k) & 1}]
    set in_final [expr {($mask_final_global  >> $k) & 1}]
    if {$in_true && $in_final}  { incr tp }
    if {!$in_true && $in_final} { incr fp }
    if {$in_true && !$in_final} { incr fn }
}
set precision 0.0; set recall 0.0; set f1 0.0
if {($tp + $fp) > 0} { set precision [expr {1.0 * $tp / ($tp + $fp)}] }
if {($tp + $fn) > 0} { set recall    [expr {1.0 * $tp / ($tp + $fn)}] }
if {($precision + $recall) > 0.0} {
    set f1 [expr {2.0 * $precision * $recall / ($precision + $recall)}]
}
set total_elapsed [expr {([clock milliseconds] - $t_start) / 1000.0}]

puts ""
puts "============================================================"
puts "AUDIT  --  $::TIER3B_LABEL  seed [format 0x%08X $::TIER3B_SEED]"
puts "============================================================"
puts [format "  RESULT_LINE label=%s seed=0x%08X passmask=0x%016lx in_cap_gt_mask=0x%016lx tp=%d fp=%d fn=%d precision=%.4f recall=%.4f f1=%.4f wall_s=%.1f" \
    $::TIER3B_LABEL $::TIER3B_SEED $mask_final_global $true_mask_in_cap $tp $fp $fn $precision $recall $f1 $total_elapsed]
puts "  In-cap GT mask:    0x[format %016lx $true_mask_in_cap]"
puts "  Recovered mask:    0x[format %016lx $mask_final_global]"
puts "  TP=$tp  FP=$fp  FN=$fn"
puts [format "  precision = %.4f" $precision]
puts [format "  recall    = %.4f" $recall]
puts [format "  F1 in-cap = %.4f" $f1]
puts [format "  total wall = %.1fs" $total_elapsed]
puts "============================================================"
