# FPGA synthesis results (Vivado 2026.1, xc7k325tffg900-2, 50 MHz, post-synthesis)

Run on 2026-11-27 with `synth/synth_culsans.tcl` in split mode (A17): the SoC with both cores as
black boxes, plus one core (`culsans_core_ooc`) synthesized out of context. Hierarchy kept, no retiming.

| Block | LUT | FF | BRAM36 | DSP |
|---|---:|---:|---:|---:|
| SoC without cores | 65,121 | 51,550 | 51.0 | 0 |
| of which CCU (`i_ccu`) | 5,052 | 5,512 | 0 | 0 |
| of which AXI crossbar | 22,148 | 21,418 | 0 | 0 |
| of which peripherals | 7,209 | 7,444 | 1.0 | 0 |
| of which DDR (MIG) | 13,494 | 8,634 | 0 | 0 |
| One core (CVA6, WB coherent D-cache) | 70,402 | 28,489 | 102.0 | 27 |
| of which cache subsystem | 12,246 | 1,557 | 102.0 | 0 |
| **Whole SoC (SoC + 2 x core)** | **205,925** | **108,528** | **255.0** | **54** |
| Device (XC7K325T) | 203,800 | 407,600 | 445 | 840 |

- CCU share of the whole SoC: 2.5 % of LUTs, 5.1 % of FFs. The paper's 1.6 % is GF22 silicon area (A13), so not directly comparable.
- Worst setup slack at 50 MHz: SoC +0.001 ns, core +1.988 ns. Both meet timing before place and route.
- The LUT total is about 1 % over the device. This is expected for a hierarchy-kept synthesis with no cross-boundary
  optimization and the cores synthesized separately (constant ports like `hart_id_i` and `boot_addr_i` are not propagated).
  The authors' flow (`authors` argument: flattened, retimed) is what fits the Genesys2 board; it needs more memory than this PC has.

## Non-blocking CCU (improvement, rtl/nbccu)

Run on 2026-12-05 with `synth/synth_culsans.tcl -tclargs nb`. This is the SoC part only, because the cores are
unchanged. The settings are the same as above. Raw output: `fpga_synth_nb_summary.txt`.

| Block | Original LUT | Non-blocking LUT | Change | Original FF | Non-blocking FF | Change |
|---|---:|---:|---:|---:|---:|---:|
| CCU (`i_ccu`) | 5,052 | 6,452 | +1,400 (+28 %) | 5,512 | 7,342 | +1,830 (+33 %) |
| SoC without cores | 65,121 | 66,521 | +1,400 | 51,550 | 53,380 | +1,830 |
| Whole SoC (SoC + 2 x core) | 205,925 | 207,325 | +0.7 % | 108,528 | 110,358 | +1.7 % |

- The CCU's share of the whole SoC goes from 2.5 % to 3.1 % of LUTs and from 5.1 % to 6.7 % of FFs.
- It does not cost twice the area, although there are two engines. The removed `ace_mux` pays for part of the
  second engine. Most of the FF growth is the second engine's request and snoop-data holders, plus the per-core
  spill registers.
- Worst setup slack at 50 MHz is +0.001 ns, the same as the original. The identical value suggests the critical path is outside the CCU,
  so timing is unchanged (not checked path by path).
