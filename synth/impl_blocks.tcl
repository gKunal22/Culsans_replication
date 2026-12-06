# Place and route single blocks of the Culsans SoC out of context (OOC) on the Genesys 2 part
# (xc7k325tffg900-2, 50 MHz). This is the implementation flow that fits a 16 GB PC: the whole SoC
# does not (see synth_culsans.tcl, "full impl", for that on a larger machine).
#
# Blocks (pass any of them; default: ccu nb):
#   ccu   the authors' coherence unit (culsans_ccu_ooc around ace_ccu_top_intf, same CCU_CFG as culsans_xilinx)
#   nb    our non-blocking coherence unit (rtl/nbccu), same wrapper
#   core  one CVA6 core with its coherent caches (culsans_core_ooc), about 1 to 2 hours
#
# Each block: synth_design (out of context, default hierarchy flattening) -> opt_design ->
# place_design -> phys_opt_design -> route_design, with a 20 ns (50 MHz) clock on clk_i.
# The block's ports are not tied to pins (out of context), so only register-to-register paths
# inside the block are timed.
#
# Prerequisite (once, in Ubuntu/WSL in the repo root): make setup
# Run from the repo root in a Windows Command Prompt where Vivado is on the PATH:
#   vivado -mode batch -nojournal -source synth/impl_blocks.tcl                     (ccu and nb)
#   vivado -mode batch -nojournal -source synth/impl_blocks.tcl -tclargs core       (one core)
#   in the Vivado Tcl Shell instead: cd C:/work/culsans_replication; set argv {ccu nb}; source synth/impl_blocks.tcl
# Results: build/impl/<block>/ (reports, routed checkpoint <block>_routed.dcp) and build/impl/summary.txt

set repo [file normalize [file join [file dirname [info script]] ..]]
cd $repo

set part xc7k325tffg900-2
if {![info exists argv] || [llength $argv] == 0} { set argv {ccu nb} }
foreach a $argv {
  if {[lsearch -exact {ccu nb core} $a] < 0} { error "unknown block '$a' (use ccu, nb or core)" }
}

set out [file normalize build/impl]
file mkdir $out
set summary $out/summary.txt

# Vivado 2026.1 helper processes deadlocked in synthesis on Windows (A17): one thread for synthesis
set_msg_config -id {[Synth 8-5858]} -new_severity "info"
set_msg_config -id {[Synth 8-4480]} -limit 1000

proc block_line {fh name} {
  set cells [get_cells -hierarchical -filter {IS_PRIMITIVE}]
  set lut  [llength [filter $cells {REF_NAME =~ LUT* || REF_NAME =~ RAMD* || REF_NAME =~ RAMS* || REF_NAME =~ SRL*}]]
  set ff   [llength [filter $cells {REF_NAME =~ FD*}]]
  set b36  [llength [filter $cells {REF_NAME =~ RAMB36*}]]
  set b18  [llength [filter $cells {REF_NAME =~ RAMB18*}]]
  set dsp  [llength [filter $cells {REF_NAME =~ DSP*}]]
  set wns  [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
  set whs  [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
  puts $fh [format "%-34s %9d %9d %7.1f %5d %10s %10s" $name $lut $ff [expr {$b36 + 0.5*$b18}] $dsp $wns $whs]
  flush $fh
}

proc run_block {blk} {
  global part out summary repo
  set fl  [expr {$blk eq "nb" ? "build/filelists/culsans_fpga_nb.tcl" : "build/filelists/culsans_fpga.tcl"}]
  if {![file exists $fl]} { error "$fl not found. Run 'make setup' in Ubuntu (WSL) in the repo root first." }
  set top [expr {$blk eq "core" ? "culsans_core_ooc" : "culsans_ccu_ooc"}]
  set wrapper [expr {$blk eq "core" ? "synth/culsans_core_ooc.sv" : "synth/culsans_ccu_ooc.sv"}]
  set d $out/$blk
  file mkdir $d
  puts "\n==== $blk: $top ====\n"

  create_project -in_memory -part $part
  # no Xilinx IP here, so Vivado does not enable the XPM library on its own (tc_sram needs it)
  set_property XPM_LIBRARIES {XPM_CDC XPM_MEMORY XPM_FIFO} [current_project]

  source $fl
  # same RAM workaround as synth_culsans.tcl (Vivado 2026.1 HOptRamOpt assertion, A17)
  set fh [open culsans/modules/cva6/vendor/pulp-platform/tech_cells_generic/src/fpga/tc_sram_xilinx.sv]
  set t2 [read $fh]; close $fh
  regsub -all {\.MEMORY_OPTIMIZATION(\s*)\(\s*"true"\s*\)} $t2 {.MEMORY_OPTIMIZATION\1( "false" )} t2
  regsub -all {\.MEMORY_PRIMITIVE(\s*)\(\s*"auto"\s*\)} $t2 {.MEMORY_PRIMITIVE\1( "block" )} t2
  set fh [open $d/tc_sram_xilinx.sv w]; puts -nonewline $fh $t2; close $fh

  set sv {}
  foreach f $culsans_sv {
    if {[string match */culsans_xilinx.sv $f]} continue
    if {[string match */src/fpga/tc_sram_xilinx.sv $f]} { lappend sv $d/tc_sram_xilinx.sv } else { lappend sv $f }
  }
  lappend sv $wrapper
  read_verilog -sv $sv
  set svh  culsans/modules/cva6/corev_apu/fpga/src/genesysii.svh
  set regs culsans/modules/cva6/vendor/pulp-platform/common_cells/include/common_cells/registers.svh
  read_verilog -sv [list $svh $regs]
  set_property -dict {file_type {Verilog Header} is_global_include 1} \
    [get_files [list [file normalize $svh] [file normalize $regs]]]

  set fh [open $d/clk.xdc w]; puts $fh "create_clock -period 20.000 -name clk \[get_ports clk_i\]"; close $fh
  read_xdc -mode out_of_context $d/clk.xdc

  set_param general.maxThreads 1
  synth_design -top $top -part $part -mode out_of_context -include_dirs $culsans_incdirs
  report_utilization -file $d/synth.utilization.rpt
  report_timing_summary -max_paths 10 -file $d/synth.timing_summary.rpt
  set fh [open $summary a]; block_line $fh "$blk post-synthesis"; close $fh

  set_param general.maxThreads 2
  opt_design
  place_design
  phys_opt_design
  route_design
  write_checkpoint -force $d/${blk}_routed.dcp
  report_utilization                                    -file $d/route.utilization.rpt
  report_utilization -hierarchical -hierarchical_depth 4 -file $d/route.utilization_hier.rpt
  report_timing_summary -max_paths 10                   -file $d/route.timing_summary.rpt
  report_route_status                                   -file $d/route.status.rpt
  report_drc                                            -file $d/route.drc.rpt
  set fh [open $summary a]; block_line $fh "$blk post-route"; close $fh
  close_project
}

set fh [open $summary a]
puts $fh "# out-of-context implementation on $part, 20 ns clock  [clock format [clock seconds] -format {%Y-%m-%d %H:%M}]"
puts $fh [format "%-34s %9s %9s %7s %5s %10s %10s" block LUT FF BRAM DSP "WNS(ns)" "WHS(ns)"]
close $fh
foreach blk $argv { run_block $blk }
set fh [open $summary a]; puts $fh ""; close $fh

puts "\n==== done; reports in $out ===="
set fh [open $summary]; puts [read $fh]; close $fh
