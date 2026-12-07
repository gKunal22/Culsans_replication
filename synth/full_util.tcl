# Whole-SoC utilization on a 16 GB PC, after opt_design, from the split-mode synthesis results.
#
# Split mode (synth_culsans.tcl) synthesizes the SoC with both cores as black boxes and one core
# on its own. opt_design refuses black boxes (DRC INBB-3), so this script fills them in:
#   1. opens the core's synthesized checkpoint (build/fpga/proj_core/.../culsans_core_ooc.dcp) and
#      writes its i_ariane cell to its own checkpoint (build/fpga/ariane_core_cell.dcp);
#   2. opens the SoC's synthesized run (build/fpga/proj or build/fpga_nb/proj), loads that
#      checkpoint into gen_ariane[0].i_ariane and gen_ariane[1].i_ariane (read_checkpoint -cell);
#   3. runs opt_design and writes the utilization of the whole SoC, total and per block.
# Nothing is synthesized again. The core is identical in both designs, so the same core netlist
# serves the original and the non-blocking SoC.
#
# Prerequisite: synth_culsans.tcl has finished (default run, and "nb" for the non-blocking SoC).
# Run from the repo root in a Windows Command Prompt where Vivado is on the PATH:
#   vivado -mode batch -nojournal -source synth/full_util.tcl                 (original SoC)
#   vivado -mode batch -nojournal -source synth/full_util.tcl -tclargs nb     (non-blocking CCU)
#   add "place" to also run place_design on the whole SoC (needs more memory and time)
# Results: build/fpga[_nb]/reports/full.summary.txt, full.utilization.rpt, full.utilization_hier.rpt

set repo [file normalize [file join [file dirname [info script]] ..]]
cd $repo
if {![info exists argv]} { set argv {} }
set nb    [expr {[lsearch -exact $argv nb] >= 0}]
set place [expr {[lsearch -exact $argv place] >= 0}]
set out   [file normalize [expr {$nb ? "build/fpga_nb" : "build/fpga"}]]
set rpt   $out/reports
set core_dcp [file normalize build/fpga/proj_core/culsans_core.runs/synth_1/culsans_core_ooc.dcp]
set coredcp  [file normalize build/fpga/ariane_core_cell.dcp]
foreach f [list $core_dcp $out/proj/culsans.xpr] {
  if {![file exists $f]} { error "$f not found; run synth/synth_culsans.tcl first (see the guide, Step 3)" }
}
set_param general.maxThreads 2

# ---- 1. core netlist ------------------------------------------------------------------------------
# (write_edif -cell writes a folder, not a file, so the cell goes into a checkpoint instead)
if {![file isfile $coredcp] || [file mtime $coredcp] < [file mtime $core_dcp]} {
  file delete -force $coredcp
  open_checkpoint $core_dcp
  write_checkpoint -force -cell [get_cells i_ariane] $coredcp
  close_design
}

# ---- 2. SoC with both cores filled in -------------------------------------------------------------
open_project $out/proj/culsans.xpr
open_run synth_1
set cores [get_cells {{gen_ariane[0].i_ariane} {gen_ariane[1].i_ariane}}]
# both cores share one definition, so filling the first may fill the second too
foreach c $cores { if {[get_property IS_BLACKBOX $c]} { read_checkpoint -cell $c $coredcp } }
foreach c $cores { if {[get_property IS_BLACKBOX $c]} { error "$c is still a black box" } }

# ---- 3. opt_design and reports ---------------------------------------------------------------------
opt_design
report_utilization                                     -file $rpt/full.utilization.rpt
report_utilization -hierarchical -hierarchical_depth 3 -file $rpt/full.utilization_hier.rpt

proc block_line {fh name cells} {
  set lut  [llength [filter $cells {REF_NAME =~ LUT* || REF_NAME =~ RAMD* || REF_NAME =~ RAMS* || REF_NAME =~ SRL*}]]
  set ff   [llength [filter $cells {REF_NAME =~ FD*}]]
  set b36  [llength [filter $cells {REF_NAME =~ RAMB36*}]]
  set b18  [llength [filter $cells {REF_NAME =~ RAMB18*}]]
  set dsp  [llength [filter $cells {REF_NAME =~ DSP*}]]
  puts $fh [format "%-40s %9d %9d %7.1f %5d" $name $lut $ff [expr {$b36 + 0.5*$b18}] $dsp]
}
proc summary {tag} {
  global rpt
  set fh [open $rpt/full.summary.txt a]
  puts $fh "# whole SoC, $tag  [clock format [clock seconds] -format {%Y-%m-%d %H:%M}]"
  puts $fh [format "%-40s %9s %9s %7s %5s" block LUT FF BRAM DSP]
  block_line $fh TOTAL [get_cells -hierarchical -filter {IS_PRIMITIVE}]
  foreach c {{gen_ariane[0].i_ariane} {gen_ariane[1].i_ariane} i_ccu LLC.i_axi_llc i_axi_xbar
             i_axi_riscv_atomics i_ariane_peripherals i_dm_top i_ddr i_xlnx_axi_clock_converter_ddr} {
    set top [get_cells -quiet -hierarchical -filter [list NAME == $c]]
    if {$top eq {}} { puts $fh [format "%-40s %s" $c "(not found)"]; continue }
    current_instance -quiet $top
    set cells [get_cells -quiet -hierarchical -filter {IS_PRIMITIVE}]
    current_instance -quiet
    block_line $fh $c $cells
  }
  puts $fh "device xc7k325t: 203800 LUT, 407600 FF, 445 BRAM36, 840 DSP"
  puts $fh "worst setup slack (ns): [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]\n"
  close $fh
}
file delete -force $rpt/full.summary.txt
summary "after opt_design"

if {$place} {
  place_design
  report_utilization -file $rpt/full.place.utilization.rpt
  summary "after place_design"
}

puts "\n==== done; reports in $rpt ===="
set fh [open $rpt/full.summary.txt]; puts [read $fh]; close $fh
