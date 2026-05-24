# run_sachs_battery_all.tcl
#
# One-shot battery: programs v38f, runs all 12 Sachs v1.2.1 configurations
# back-to-back, dumps RESULT_LINE markers stdout-side for easy harvesting.
#
# Configurations (6 levers × 2 seeds = 12):
#   D    threshold = 0x1A30 (strict, ~chi-sq alpha 0.01), cond (0,1), pairs 0..31
#   E1   threshold = 0x14CD, cond (1,3) (PKA, Raf),  pairs 0..31
#   E2   threshold = 0x14CD, cond (3,4) (Raf, Mek),  pairs 0..31
#   E3   threshold = 0x14CD, cond (4,5) (Mek, Erk),  pairs 0..31
#   A_A  threshold = 0x14CD, cond (0,1), pairs 0..31  (pass A of multipass)
#   A_B  threshold = 0x14CD, cond (0,1), pairs 32..54 (pass B of multipass)
#
# Each seed = {0xC0FFEE12, 0xDEADBEEF}.
# Total chip time: 12 * ~180s = ~36 min.

connect

set BITSTREAM "D:/nxpu-ai/nxpu_top_v38f_bram.bit"
set DRIVER    "D:/nxpu-ai/run_sachs_battery.tcl"

set SEEDS    {0xC0FFEE12 0xDEADBEEF}

# Each entry: {label threshold cond_i cond_j pair_offset n_pairs}
set CONFIGS {
    {D    0x1A30 0 1  0 32}
    {E1   0x14CD 1 3  0 32}
    {E2   0x14CD 3 4  0 32}
    {E3   0x14CD 4 5  0 32}
    {A_A  0x14CD 0 1  0 32}
    {A_B  0x14CD 0 1 32 23}
}

set n_runs 0
foreach cfg $CONFIGS {
    foreach seed $SEEDS {
        set label   [lindex $cfg 0]
        set thresh  [lindex $cfg 1]
        set ci      [lindex $cfg 2]
        set cj      [lindex $cfg 3]
        set poff    [lindex $cfg 4]
        set npairs  [lindex $cfg 5]

        puts ""
        puts "############################################################"
        puts "## RUN [expr {$n_runs + 1}]/12  label=$label  seed=$seed"
        puts "############################################################"

        # Reset chip state by reprogramming the FPGA each run
        # Need a PL target to program; pick the first PL TAP.
        targets -set -filter {name =~ "PL"}
        fpga -f $BITSTREAM
        after 500
        # Now JTAG2AXI shows up — bind to it for the AXI mrd/mwr calls
        targets -set -filter {name =~ "JTAG2AXI"}
        after 200

        # Set per-run globals BEFORE sourcing the driver
        set ::TIER3B_SEED        $seed
        set ::TIER3B_THRESHOLD   $thresh
        set ::TIER3B_COND_I      $ci
        set ::TIER3B_COND_J      $cj
        set ::TIER3B_PAIR_OFFSET $poff
        set ::TIER3B_N_PAIRS     $npairs
        set ::TIER3B_LABEL       $label

        source $DRIVER

        # Wipe globals so the next run definitely re-initializes
        unset -nocomplain ::TIER3B_SEED        ::TIER3B_THRESHOLD
        unset -nocomplain ::TIER3B_COND_I      ::TIER3B_COND_J
        unset -nocomplain ::TIER3B_PAIR_OFFSET ::TIER3B_N_PAIRS
        unset -nocomplain ::TIER3B_LABEL

        incr n_runs
    }
}

puts ""
puts "############################################################"
puts "## BATTERY COMPLETE -- $n_runs runs"
puts "############################################################"
exit
