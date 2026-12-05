// Copyright (c) 2014-2018 ETH Zurich, University of Bologna
// Copyright (c) 2023 PlanV GmbH
//
// Copyright and related rights are licensed under the Solderpad Hardware
// License, Version 0.51 (the "License"); you may not use this file except in
// compliance with the License.  You may obtain a copy of the License at
// http://solderpad.org/licenses/SHL-0.51. Unless required by applicable law
// or agreed to in writing, software, hardware and materials distributed under
// this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
// CONDITIONS OF ANY KIND, either express or implied. See the License for the
// specific language governing permissions and limitations under the License.

// ace_ccu_top (non-blocking variant), Culsans replication project.
// Derived from the authors' ace_ccu_top.sv. The single ccu_fsm behind a round-robin ace_mux is
// replaced by one ccu_fsm_nb engine per core. Engine i serves core i's shareable requests and
// snoops the other core. Two engines run at the same time unless they target the same cache
// line; a same-cycle tie on one line is broken round-robin.
// Define CCU_NB_SERIALIZE to block whenever the other engine is busy (control experiment: the
// same datapath, but only one coherent transaction at a time, like the original CCU).
// Currently NoSlvPorts must be 2 (each core is snooped by exactly one engine).
`include "ace/assign.svh"
`include "ace/typedef.svh"

module ace_ccu_top
  import cf_math_pkg::idx_width;
#(
  parameter ace_pkg::ccu_cfg_t Cfg = '0,
  parameter bit  ATOPs             = 1'b1,
  parameter type slv_aw_chan_t     = logic,
  parameter type mst_aw_chan_t     = logic,
  parameter type mst_stg_aw_chan_t = logic,
  parameter type w_chan_t          = logic,
  parameter type slv_b_chan_t      = logic,
  parameter type mst_b_chan_t      = logic,
  parameter type mst_stg_b_chan_t  = logic,
  parameter type slv_ar_chan_t     = logic,
  parameter type mst_ar_chan_t     = logic,
  parameter type mst_stg_ar_chan_t = logic,
  parameter type slv_r_chan_t      = logic,
  parameter type mst_r_chan_t      = logic,
  parameter type mst_stg_r_chan_t  = logic,
  parameter type slv_req_t         = logic,
  parameter type slv_resp_t        = logic,
  parameter type mst_req_t         = logic,
  parameter type mst_resp_t        = logic,
  parameter type mst_stg_req_t     = logic,
  parameter type mst_stg_resp_t    = logic,
  parameter type snoop_req_t       = logic,
  parameter type snoop_resp_t      = logic

) (
  input  logic                             clk_i,
  input  logic                             rst_ni,
  input  logic                             test_i,
  input  slv_req_t    [Cfg.NoSlvPorts-1:0] slv_ports_req_i,
  output slv_resp_t   [Cfg.NoSlvPorts-1:0] slv_ports_resp_o,
  output snoop_req_t  [Cfg.NoSlvPorts-1:0] slv_snp_req_o,
  input  snoop_resp_t [Cfg.NoSlvPorts-1:0] slv_snp_resp_i,
  output mst_req_t                         mst_ports_req_o,
  input  mst_resp_t                        mst_ports_resp_i
);


localparam int unsigned N       = Cfg.NoSlvPorts;
localparam int unsigned IdxBits = $clog2(N);

// signals from the ace_demuxes
slv_req_t  [N-1:0] [1:0]      slv_reqs;   // [0] non-shareable, [1] shareable
slv_resp_t [N-1:0] [1:0]      slv_resps;
// memory mux inputs: N non-shareable ports, then N engine ports
mst_stg_req_t  [2*N-1:0]      mst_reqs;
mst_stg_resp_t [2*N-1:0]      mst_resps;
mst_stg_req_t  [2*N-1:0]      mst_reqs_tmp;
// engine side
mst_stg_req_t  [N-1:0]        eng_req_in,  eng_req_sp;
mst_stg_resp_t [N-1:0]        eng_resp_out, eng_resp_sp;
mst_stg_req_t  [N-1:0]        eng_mem_req;
mst_stg_resp_t [N-1:0]        eng_mem_resp;
snoop_req_t    [N-1:0][N-1:0] eng_snp_req;   // [engine][core]
snoop_resp_t   [N-1:0][N-1:0] eng_snp_resp;
// conflict interface
logic [N-1:0]        eng_block, eng_busy, eng_req_valid, eng_start;
logic [N-1:0][63:0]  eng_busy_line, eng_req_line;
logic                rr_q, rr_d;   // which engine wins a same-line tie

logic [N-1:0]    slv_aw_select, slv_ar_select;

// pragma translate_off
initial begin
  assert (N == 2) else $fatal(1, "non-blocking ace_ccu_top supports NoSlvPorts == 2 only");
end
// pragma translate_on

for (genvar i = 0; i < N; i++) begin : gen_slv_port_demux
    ace_trs_dec #(
      .slv_ace_req_t  (       slv_req_t        )
    ) i_ace_trs_dec (
      .slv_reqs_i     (   slv_ports_req_i[i]   ),
      .snoop_aw_trs   (   slv_aw_select[i]     ),
      .snoop_ar_trs   (   slv_ar_select[i]     )
    );

    axi_demux #(
      .AxiIdWidth     ( Cfg.AxiIdWidthSlvPorts ),
      .AtopSupport    ( ATOPs                  ),
      .aw_chan_t      ( slv_aw_chan_t          ),
      .w_chan_t       ( w_chan_t               ),
      .b_chan_t       ( slv_b_chan_t           ),
      .ar_chan_t      ( slv_ar_chan_t          ),
      .r_chan_t       ( slv_r_chan_t           ),
      .axi_req_t      ( slv_req_t              ),
      .axi_resp_t     ( slv_resp_t             ),
      .NoMstPorts     ( 2                      ),
      .MaxTrans       ( Cfg.MaxMstTrans        ),
      .AxiLookBits    ( Cfg.AxiIdUsedSlvPorts  ),
      .UniqueIds      ( Cfg.UniqueIds          ),
      .SpillAw        ( Cfg.LatencyMode[9]     ),
      .SpillW         ( Cfg.LatencyMode[8]     ),
      .SpillB         ( Cfg.LatencyMode[7]     ),
      .SpillAr        ( Cfg.LatencyMode[6]     ),
      .SpillR         ( Cfg.LatencyMode[5]     )
    ) i_axi_demux (
      .clk_i,
      .rst_ni,
      .test_i,
      .slv_req_i       ( slv_ports_req_i[i]    ),
      .slv_aw_select_i ( slv_aw_select[i]      ),
      .slv_ar_select_i ( slv_ar_select[i]      ),
      .slv_resp_o      ( slv_ports_resp_o[i]   ),
      .mst_reqs_o      ( slv_reqs[i]           ),
      .mst_resps_i     ( slv_resps[i]          )
    );
end

axi_mux #(
  .SlvAxiIDWidth ( Cfg.AxiIdWidthSlvPorts+IdxBits ),
  .slv_aw_chan_t ( mst_stg_aw_chan_t      ),
  .mst_aw_chan_t ( mst_aw_chan_t          ),
  .w_chan_t      ( w_chan_t               ),
  .slv_b_chan_t  ( mst_stg_b_chan_t       ),
  .mst_b_chan_t  ( mst_b_chan_t           ),
  .slv_ar_chan_t ( mst_stg_ar_chan_t      ),
  .mst_ar_chan_t ( mst_ar_chan_t          ),
  .slv_r_chan_t  ( mst_stg_r_chan_t       ),
  .mst_r_chan_t  ( mst_r_chan_t           ),
  .slv_req_t     ( mst_stg_req_t          ),
  .slv_resp_t    ( mst_stg_resp_t         ),
  .mst_req_t     ( mst_req_t              ),
  .mst_resp_t    ( mst_resp_t             ),
  .NoSlvPorts    ( 2*N                    ), // N non-shareable + N engines (same ID width as N+1 for N=2)
  .MaxWTrans     ( Cfg.MaxMstTrans        ),
  .FallThrough   ( Cfg.FallThrough        ),
  .SpillAw       ( Cfg.LatencyMode[4]     ),
  .SpillW        ( Cfg.LatencyMode[3]     ),
  .SpillB        ( Cfg.LatencyMode[2]     ),
  .SpillAr       ( Cfg.LatencyMode[1]     ),
  .SpillR        ( Cfg.LatencyMode[0]     )
) i_axi_mux (
  .clk_i,
  .rst_ni,
  .test_i,
  .slv_reqs_i  ( mst_reqs         ),
  .slv_resps_o ( mst_resps        ),
  .mst_req_o   ( mst_ports_req_o  ),
  .mst_resp_i  ( mst_ports_resp_i )
);

// non-shareable transactions straight to memory (unchanged)
for (genvar i = 0; i < N; i++) begin : gen_non_shared_conn
  `ACE_ASSIGN_REQ_STRUCT(mst_reqs_tmp[i], slv_reqs[i][0])
  `ACE_ASSIGN_RESP_STRUCT(slv_resps[i][0], mst_resps[i])
  always_comb begin
    mst_reqs[i] = mst_reqs_tmp[i];
    mst_reqs[i].aw.user[IdxBits-1:0] = i[IdxBits-1:0];
    mst_reqs[i].ar.user[IdxBits-1:0] = i[IdxBits-1:0];
  end
end

for (genvar i = 0; i < N; i++) begin : gen_engine
  // --- request path: core i shareable port -> {i, id} -> spill regs -> engine i
  // (the spill registers take the place of the original ace_mux output registers)
  mst_stg_req_t eng_req_raw;
  `ACE_ASSIGN_REQ_STRUCT(eng_req_raw, slv_reqs[i][1])
  always_comb begin
    eng_req_in[i]       = eng_req_raw;
    eng_req_in[i].aw.id = {i[IdxBits-1:0], slv_reqs[i][1].aw.id};
    eng_req_in[i].ar.id = {i[IdxBits-1:0], slv_reqs[i][1].ar.id};
  end
  `ACE_ASSIGN_RESP_STRUCT(slv_resps[i][1], eng_resp_sp[i])

  // carry the fields not covered by the spill registers
  assign eng_req_sp[i].wack = eng_req_in[i].wack;
  assign eng_req_sp[i].rack = eng_req_in[i].rack;

  spill_register #(.T(mst_stg_aw_chan_t), .Bypass(~Cfg.LatencyMode[4])) i_aw_sp (
    .clk_i, .rst_ni,
    .valid_i ( eng_req_in[i].aw_valid ), .ready_o ( eng_resp_sp[i].aw_ready ), .data_i ( eng_req_in[i].aw ),
    .valid_o ( eng_req_sp[i].aw_valid ), .ready_i ( eng_resp_out[i].aw_ready ), .data_o ( eng_req_sp[i].aw ));
  spill_register #(.T(w_chan_t), .Bypass(~Cfg.LatencyMode[3])) i_w_sp (
    .clk_i, .rst_ni,
    .valid_i ( eng_req_in[i].w_valid ), .ready_o ( eng_resp_sp[i].w_ready ), .data_i ( eng_req_in[i].w ),
    .valid_o ( eng_req_sp[i].w_valid ), .ready_i ( eng_resp_out[i].w_ready ), .data_o ( eng_req_sp[i].w ));
  spill_register #(.T(mst_stg_b_chan_t), .Bypass(~Cfg.LatencyMode[2])) i_b_sp (
    .clk_i, .rst_ni,
    .valid_i ( eng_resp_out[i].b_valid ), .ready_o ( eng_req_sp[i].b_ready ), .data_i ( eng_resp_out[i].b ),
    .valid_o ( eng_resp_sp[i].b_valid ), .ready_i ( eng_req_in[i].b_ready ), .data_o ( eng_resp_sp[i].b ));
  spill_register #(.T(mst_stg_ar_chan_t), .Bypass(~Cfg.LatencyMode[1])) i_ar_sp (
    .clk_i, .rst_ni,
    .valid_i ( eng_req_in[i].ar_valid ), .ready_o ( eng_resp_sp[i].ar_ready ), .data_i ( eng_req_in[i].ar ),
    .valid_o ( eng_req_sp[i].ar_valid ), .ready_i ( eng_resp_out[i].ar_ready ), .data_o ( eng_req_sp[i].ar ));
  spill_register #(.T(mst_stg_r_chan_t), .Bypass(~Cfg.LatencyMode[0])) i_r_sp (
    .clk_i, .rst_ni,
    .valid_i ( eng_resp_out[i].r_valid ), .ready_o ( eng_req_sp[i].r_ready ), .data_i ( eng_resp_out[i].r ),
    .valid_o ( eng_resp_sp[i].r_valid ), .ready_i ( eng_req_in[i].r_ready ), .data_o ( eng_resp_sp[i].r ));

  // --- engine i memory port -> memory mux port N+i, user = core bits of the id (as original)
  `ACE_ASSIGN_REQ_STRUCT(mst_reqs_tmp[N+i], eng_mem_req[i])
  `ACE_ASSIGN_RESP_STRUCT(eng_mem_resp[i], mst_resps[N+i])
  always_comb begin
    mst_reqs[N+i] = mst_reqs_tmp[N+i];
    mst_reqs[N+i].aw.user[IdxBits-1:0] = mst_reqs_tmp[N+i].aw.id[Cfg.AxiIdWidthSlvPorts +: IdxBits];
    mst_reqs[N+i].ar.user[IdxBits-1:0] = mst_reqs_tmp[N+i].ar.id[Cfg.AxiIdWidthSlvPorts +: IdxBits];
  end

  // --- snoop responses: engine i sees core j's response for j != i, nothing on its own port
  for (genvar j = 0; j < N; j++) begin : gen_snp_resp
    assign eng_snp_resp[i][j] = (i == j) ? '0 : slv_snp_resp_i[j];
  end

  ccu_fsm_nb #(
    .DcacheLineWidth ( Cfg.DcacheLineWidth    ),
    .AxiDataWidth    ( Cfg.AxiDataWidth       ),
    .NoMstPorts      ( N                      ),
    .SlvAxiIDWidth   ( Cfg.AxiIdWidthSlvPorts ),
    .mst_req_t       ( mst_stg_req_t          ),
    .mst_resp_t      ( mst_stg_resp_t         ),
    .snoop_req_t     ( snoop_req_t            ),
    .snoop_resp_t    ( snoop_resp_t           )
  ) i_fsm (
    .clk_i,
    .rst_ni,
    .ccu_req_i       ( eng_req_sp[i]      ),
    .ccu_resp_o      ( eng_resp_out[i]    ),
    .ccu_req_o       ( eng_mem_req[i]     ),
    .ccu_resp_i      ( eng_mem_resp[i]    ),
    .s2m_req_o       ( eng_snp_req[i]     ),
    .m2s_resp_i      ( eng_snp_resp[i]    ),
    .block_i         ( eng_block[i]       ),
    .busy_o          ( eng_busy[i]        ),
    .busy_line_o     ( eng_busy_line[i]   ),
    .req_valid_o     ( eng_req_valid[i]   ),
    .req_line_o      ( eng_req_line[i]    ),
    .start_o         ( eng_start[i]       )
  );
end

// snoop requests to core j come from the other engine (N == 2)
for (genvar j = 0; j < N; j++) begin : gen_snp_req
  assign slv_snp_req_o[j] = eng_snp_req[1-j][j];
end

// conflict check between the two engines
for (genvar i = 0; i < N; i++) begin : gen_block
  localparam int unsigned J = 1 - i;
  logic tie_lose;
  // both idle with a request this cycle and engine J holds priority
  assign tie_lose = eng_req_valid[J] & (rr_q == J[0]);
`ifdef CCU_NB_SERIALIZE
  assign eng_block[i] = eng_busy[J] | tie_lose;
`else
  assign eng_block[i] = (eng_busy[J]  & (eng_busy_line[J] == eng_req_line[i])) |
                        (tie_lose     & (eng_req_line[J]  == eng_req_line[i]));
`endif
end

// round robin: priority passes to the other engine whenever the holder starts a transaction
assign rr_d = eng_start[rr_q] ? ~rr_q : rr_q;
always_ff @(posedge clk_i, negedge rst_ni) begin
  if (!rst_ni) rr_q <= 1'b0;
  else         rr_q <= rr_d;
end

endmodule



module ace_ccu_top_intf
  import cf_math_pkg::idx_width;
#(
  parameter ace_pkg::ccu_cfg_t Cfg      = '0,
  parameter bit ATOPS                   = 1'b1
) (
  input  logic     clk_i,
  input  logic     rst_ni,
  input  logic     test_i,
  SNOOP_BUS.Slave  snoop_ports [Cfg.NoSlvPorts-1:0],
  ACE_BUS.Slave    slv_ports   [Cfg.NoSlvPorts-1:0],
  AXI_BUS.Master   mst_ports
);

  localparam int unsigned AxiIdWidthMstPortsStage = Cfg.AxiIdWidthSlvPorts +$clog2(Cfg.NoSlvPorts);
  localparam int unsigned AxiIdWidthMstPorts = AxiIdWidthMstPortsStage + $clog2(Cfg.NoSlvPorts+1);

  typedef logic [AxiIdWidthMstPortsStage-1:0] id_mst_stg_t;
  typedef logic [AxiIdWidthMstPorts     -1:0] id_mst_t;
  typedef logic [Cfg.AxiIdWidthSlvPorts -1:0] id_slv_t;
  typedef logic [Cfg.AxiAddrWidth       -1:0] addr_t;
  typedef logic [Cfg.AxiDataWidth       -1:0] data_t;
  typedef logic [Cfg.AxiDataWidth/8     -1:0] strb_t;
  typedef logic [Cfg.AxiUserWidth       -1:0] user_t;

    // snoop channel conversion
  `ACE_TYPEDEF_AW_CHAN_T(mst_ace_stg_aw_chan_t, addr_t, id_mst_stg_t, user_t)
  `ACE_TYPEDEF_AW_CHAN_T(mst_ace_aw_chan_t, addr_t, id_mst_t, user_t)
  `ACE_TYPEDEF_AW_CHAN_T(slv_ace_aw_chan_t, addr_t, id_slv_t, user_t)
  `ACE_TYPEDEF_AR_CHAN_T(mst_ace_stg_ar_chan_t, addr_t, id_mst_stg_t, user_t)
  `ACE_TYPEDEF_AR_CHAN_T(mst_ace_ar_chan_t, addr_t, id_mst_t, user_t)
  `ACE_TYPEDEF_AR_CHAN_T(slv_ace_ar_chan_t, addr_t, id_slv_t, user_t)
  `AXI_TYPEDEF_W_CHAN_T(w_chan_t, data_t, strb_t, user_t)
  `AXI_TYPEDEF_B_CHAN_T(mst_stg_b_chan_t, id_mst_stg_t, user_t)
  `AXI_TYPEDEF_B_CHAN_T(mst_b_chan_t, id_mst_t, user_t)
  `AXI_TYPEDEF_B_CHAN_T(slv_b_chan_t, id_slv_t, user_t)
  `ACE_TYPEDEF_R_CHAN_T(mst_ace_stg_r_chan_t, data_t, id_mst_stg_t, user_t)
  `ACE_TYPEDEF_R_CHAN_T(mst_ace_r_chan_t, data_t, id_mst_t, user_t)
  `ACE_TYPEDEF_R_CHAN_T(slv_ace_r_chan_t, data_t, id_slv_t, user_t)
  `ACE_TYPEDEF_REQ_T(mst_ace_stg_req_t, mst_ace_stg_aw_chan_t, w_chan_t, mst_ace_stg_ar_chan_t)
  `ACE_TYPEDEF_REQ_T(mst_ace_req_t, mst_ace_aw_chan_t, w_chan_t, mst_ace_ar_chan_t)
  `ACE_TYPEDEF_REQ_T(slv_ace_req_t, slv_ace_aw_chan_t, w_chan_t, slv_ace_ar_chan_t)
  `ACE_TYPEDEF_RESP_T(mst_ace_stg_resp_t, mst_stg_b_chan_t, mst_ace_stg_r_chan_t)
  `ACE_TYPEDEF_RESP_T(mst_ace_resp_t, mst_b_chan_t, mst_ace_r_chan_t)
  `ACE_TYPEDEF_RESP_T(slv_ace_resp_t, slv_b_chan_t, slv_ace_r_chan_t)
  `SNOOP_TYPEDEF_AC_CHAN_T(snoop_ac_t, addr_t)
  `SNOOP_TYPEDEF_CD_CHAN_T(snoop_cd_t, data_t)
  `SNOOP_TYPEDEF_CR_CHAN_T(snoop_cr_t)
  `SNOOP_TYPEDEF_REQ_T(snoop_req_t, snoop_ac_t)
  `SNOOP_TYPEDEF_RESP_T(snoop_resp_t, snoop_cd_t, snoop_cr_t)


  mst_ace_req_t                           mst_ace_reqs;
  mst_ace_resp_t                          mst_ace_resps;
  slv_ace_req_t     [Cfg.NoSlvPorts-1:0]  slv_ace_reqs;
  slv_ace_resp_t    [Cfg.NoSlvPorts-1:0]  slv_ace_resps;
  snoop_req_t       [Cfg.NoSlvPorts-1:0]  snoop_reqs;
  snoop_resp_t      [Cfg.NoSlvPorts-1:0]  snoop_resps;


  /// Assigning ACE request from CCU Mux to slave(RAM)
  `AXI_ASSIGN_FROM_REQ(mst_ports, mst_ace_reqs)
  /// Assigning AXI response from slave (RAM) to CCU mux which accepts only ACE type response
  `ACE_ASSIGN_TO_RESP(mst_ace_resps, mst_ports)


  for (genvar i = 0; i < Cfg.NoSlvPorts; i++) begin : gen_assign_slv
    `ACE_ASSIGN_TO_REQ(slv_ace_reqs[i], slv_ports[i])
    `ACE_ASSIGN_FROM_RESP(slv_ports[i], slv_ace_resps[i])
    /// Assigning SNOOP request from CCU logic to master
    `SNOOP_ASSIGN_FROM_REQ(snoop_ports[i], snoop_reqs[i])
    /// Assigning SNOOP response from master to CCU logic
    `SNOOP_ASSIGN_TO_RESP(snoop_resps[i], snoop_ports[i])
  end


  ace_ccu_top #(
    .Cfg                ( Cfg                   ),
    .ATOPs              ( ATOPS                 ),
    .slv_aw_chan_t      ( slv_ace_aw_chan_t     ),
    .mst_stg_aw_chan_t  ( mst_ace_stg_aw_chan_t ),
    .mst_aw_chan_t      ( mst_ace_aw_chan_t     ),
    .w_chan_t           ( w_chan_t              ),
    .slv_b_chan_t       ( slv_b_chan_t          ),
    .mst_b_chan_t       ( mst_b_chan_t          ),
    .mst_stg_b_chan_t   ( mst_stg_b_chan_t      ),
    .slv_ar_chan_t      ( slv_ace_ar_chan_t     ),
    .mst_ar_chan_t      ( mst_ace_ar_chan_t     ),
    .mst_stg_ar_chan_t  ( mst_ace_stg_ar_chan_t ),
    .slv_r_chan_t       ( slv_ace_r_chan_t      ),
    .mst_r_chan_t       ( mst_ace_r_chan_t      ),
    .mst_stg_r_chan_t   ( mst_ace_stg_r_chan_t  ),
    .slv_req_t          ( slv_ace_req_t         ),
    .slv_resp_t         ( slv_ace_resp_t        ),
    .mst_req_t          ( mst_ace_req_t         ),
    .mst_resp_t         ( mst_ace_resp_t        ),
    .mst_stg_req_t      ( mst_ace_stg_req_t     ),
    .mst_stg_resp_t     ( mst_ace_stg_resp_t    ),
    .snoop_req_t        ( snoop_req_t           ),
    .snoop_resp_t       ( snoop_resp_t          )
  ) i_ccu_top (
    .clk_i,
    .rst_ni,
    .test_i,
    .slv_ports_req_i    ( slv_ace_reqs          ),
    .slv_ports_resp_o   ( slv_ace_resps         ),
    .slv_snp_req_o      ( snoop_reqs            ),
    .slv_snp_resp_i     ( snoop_resps           ),
    .mst_ports_req_o    ( mst_ace_reqs          ),
    .mst_ports_resp_i   ( mst_ace_resps         )
  );

endmodule
