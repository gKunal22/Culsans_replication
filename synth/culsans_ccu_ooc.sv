// The Culsans coherence unit (CCU) exactly as instantiated in culsans_xilinx (i_ccu), with plain
// struct ports, for out-of-context synthesis and place-and-route of the CCU on its own
// (synth/impl_blocks.tcl). The same wrapper builds the original CCU or the non-blocking one
// (rtl/nbccu), depending on which file list is read: both define ace_ccu_top_intf.
`include "axi/typedef.svh"
`include "axi/assign.svh"
`include "ace/assign.svh"

package culsans_ccu_ooc_pkg;
  `AXI_TYPEDEF_ALL(mst,
                   logic [63:0],
                   logic [culsans_pkg::IdWidthToXbar-1:0],
                   logic [63:0],
                   logic [7:0],
                   logic [ariane_pkg::AXI_USER_WIDTH-1:0])
endpackage

module culsans_ccu_ooc (
  input  logic                                          clk_i,
  input  logic                                          rst_ni,
  // the two cores' ACE ports (same types as gen_ariane[i].i_ariane's axi_req_o / axi_resp_i)
  input  ariane_ace::req_t  [culsans_pkg::NB_CORES-1:0] core_req_i,
  output ariane_ace::resp_t [culsans_pkg::NB_CORES-1:0] core_resp_o,
  // the CCU's master port towards the AXI crossbar (to_xbar[0] in culsans_xilinx)
  output culsans_ccu_ooc_pkg::mst_req_t                 mst_req_o,
  input  culsans_ccu_ooc_pkg::mst_resp_t                mst_resp_i
);
  localparam int unsigned AxiAddrWidth = 64;
  localparam int unsigned AxiDataWidth = 64;
  localparam int unsigned AxiUserWidth = ariane_pkg::AXI_USER_WIDTH;

  ACE_BUS #(
    .AXI_ADDR_WIDTH ( AxiAddrWidth         ),
    .AXI_DATA_WIDTH ( AxiDataWidth         ),
    .AXI_ID_WIDTH   ( culsans_pkg::IdWidth ),
    .AXI_USER_WIDTH ( AxiUserWidth         )
  ) core_to_CCU[culsans_pkg::NB_CORES-1:0]();

  SNOOP_BUS #(
    .SNOOP_ADDR_WIDTH ( AxiAddrWidth ),
    .SNOOP_DATA_WIDTH ( AxiDataWidth )
  ) CCU_to_core[culsans_pkg::NB_CORES-1:0]();

  AXI_BUS #(
    .AXI_ADDR_WIDTH ( AxiAddrWidth                ),
    .AXI_DATA_WIDTH ( AxiDataWidth                ),
    .AXI_ID_WIDTH   ( culsans_pkg::IdWidthToXbar  ),
    .AXI_USER_WIDTH ( AxiUserWidth                )
  ) to_xbar();

  for (genvar i = 0; i < culsans_pkg::NB_CORES; i++) begin : gen_core_ports
    `ACE_ASSIGN_FROM_REQ(core_to_CCU[i], core_req_i[i])
    `ACE_ASSIGN_TO_RESP(core_resp_o[i], core_to_CCU[i])
    `SNOOP_ASSIGN_FROM_RESP(CCU_to_core[i], core_req_i[i])
    `SNOOP_ASSIGN_TO_REQ(core_resp_o[i], CCU_to_core[i])
  end

  `AXI_ASSIGN_TO_REQ(mst_req_o, to_xbar)
  `AXI_ASSIGN_FROM_RESP(to_xbar, mst_resp_i)

  // identical to CCU_CFG in culsans_xilinx
  localparam ace_pkg::ccu_cfg_t CCU_CFG = '{
    NoSlvPorts: culsans_pkg::NB_CORES,
    MaxMstTrans: 2,
    MaxSlvTrans: 2,
    FallThrough: 1'b0,
    LatencyMode: ace_pkg::CUT_ALL_PORTS,
    AxiIdWidthSlvPorts: culsans_pkg::IdWidth,
    AxiIdUsedSlvPorts: culsans_pkg::IdWidth,
    UniqueIds: 1'b1,
    DcacheLineWidth: ariane_pkg::DCACHE_LINE_WIDTH,
    AxiAddrWidth: AxiAddrWidth,
    AxiUserWidth: AxiUserWidth,
    AxiDataWidth: AxiDataWidth
  };

  ace_ccu_top_intf #(
    .Cfg ( CCU_CFG )
  ) i_ccu (
    .clk_i       ( clk_i       ),
    .rst_ni      ( rst_ni      ),
    .test_i      ( 1'b0        ),
    .slv_ports   ( core_to_CCU ),
    .snoop_ports ( CCU_to_core ),
    .mst_ports   ( to_xbar     )
  );
endmodule
