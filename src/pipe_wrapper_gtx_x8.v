// SPDX-License-Identifier: CERN-OHL-P
`timescale 1ns / 1ps

// Multi-lane (1..8) GTXE2 PIPE wrapper for Kintex-7 openXC7 (Quad 116 + Quad 115)
// Fixes FSM_TXSYNC deadlock (uses GTX TX elastic buffer for Gen1/Gen2) and
// feeds Quad 115 (lanes 4..7) via fuzzed GTXE2_COMMON.GTGREFCLK -> QPLL.
module pipe_wrapper_gtx_x8 # (
    parameter PCIE_SIM_MODE                 = "FALSE",
    parameter PCIE_SIM_SPEEDUP              = "FALSE",
    parameter PCIE_SIM_TX_EIDLE_DRIVE_LEVEL = "1",
    parameter PCIE_GT_DEVICE                = "GTX",
    parameter PCIE_USE_MODE                 = "3.0",
    parameter PCIE_PLL_SEL                  = "CPLL",
    parameter PCIE_LPM_DFE                  = "LPM",
    parameter PCIE_ASYNC_EN                 = "FALSE",
    parameter PCIE_TXBUF_EN                 = "TRUE",
    parameter PCIE_CHAN_BOND                = 1,
    parameter PCIE_CHAN_BOND_EN             = "TRUE",
    parameter PCIE_LANE                     = 8,
    parameter PCIE_LINK_SPEED               = 2,
    parameter PCIE_REFCLK_FREQ              = 0,
    parameter PCIE_TX_EIDLE_ASSERT_DELAY    = 3'd2,
    parameter PCIE_OOBCLK_MODE              = 1
) (
    input                               PIPE_CLK,       // Direct IBUFDS_GTE2 (Quad 116 J8/J7)
    input                               PIPE_CLK_BUFG,  // 100 MHz BUFG (from lane 0 TXOUTCLK) for Quad 115 GTGREFCLK
    input                               PIPE_RESET_N,

    output                              PIPE_PCLK,
    input       [(PCIE_LANE*32)-1:0]    PIPE_TXDATA,
    input       [(PCIE_LANE*4)-1:0]     PIPE_TXDATAK,
    output      [PCIE_LANE-1:0]         PIPE_TXP,
    output      [PCIE_LANE-1:0]         PIPE_TXN,

    input       [PCIE_LANE-1:0]         PIPE_RXP,
    input       [PCIE_LANE-1:0]         PIPE_RXN,
    output      [(PCIE_LANE*32)-1:0]    PIPE_RXDATA,
    output      [(PCIE_LANE*4)-1:0]     PIPE_RXDATAK,

    input                               PIPE_TXDETECTRX,
    input       [PCIE_LANE-1:0]         PIPE_TXELECIDLE,
    input       [PCIE_LANE-1:0]         PIPE_TXCOMPLIANCE,
    input       [PCIE_LANE-1:0]         PIPE_RXPOLARITY,
    input       [(PCIE_LANE*2)-1:0]     PIPE_POWERDOWN,
    input       [1:0]                   PIPE_RATE,

    input       [2:0]                   PIPE_TXMARGIN,
    input                               PIPE_TXSWING,
    input       [PCIE_LANE-1:0]         PIPE_TXDEEMPH,

    output      [PCIE_LANE-1:0]         PIPE_RXVALID,
    output      [PCIE_LANE-1:0]         PIPE_PHYSTATUS,
    output      [PCIE_LANE-1:0]         PIPE_PHYSTATUS_RST,
    output      [PCIE_LANE-1:0]         PIPE_RXELECIDLE,
    output      [PCIE_LANE-1:0]         PIPE_EYESCANDATAERROR,
    output      [(PCIE_LANE*3)-1:0]     PIPE_RXSTATUS,

    input                               PIPE_MMCM_RST_N,
    output                              PIPE_PCLK_LOCK,
    output      [PCIE_LANE-1:0]         PIPE_RXCHANISALIGNED,

    input                               PIPE_PCLK_IN,
    input                               PIPE_RXUSRCLK_IN,
    input                               PIPE_DCLK_IN,
    input                               PIPE_OOBCLK_IN,
    input                               PIPE_MMCM_LOCK_IN,
    output                              PIPE_TXOUTCLK_OUT,

    // Diagnostics
    output      [4:0]                   gt_reset_fsm,
    output      [PCIE_LANE-1:0]         dbg_cpll_lock,
    output      [1:0]                   dbg_qpll_lock,
    output      [PCIE_LANE-1:0]         dbg_txresetdone,
    output      [PCIE_LANE-1:0]         dbg_rxresetdone
);
    localparam CPLL_CFG        = 24'hA407CC;
    localparam CLKMUX_PD       = 1'd1;
    localparam CPLL_REFCLK_DIV = 1;
    localparam CPLL_FBDIV_45   = 5;
    localparam CPLL_FBDIV      = 5;
    localparam CLK25_DIV       = 4;
    localparam RXCDR_CFG_GTX   = (PCIE_ASYNC_EN == "TRUE") ? 72'h03_8000_23FF_1020_0020 : 72'h03_0000_23FF_1020_0020;
    localparam TX_RXDETECT_CFG = 14'd100;
    localparam TX_RXDETECT_REF = 3'b011;
    localparam OOBCLK_SEL      = (PCIE_OOBCLK_MODE == 0) ? 1'd0 : 1'd1;
    localparam PCS_RSVD_ATTR   = {44'h0000000001C, OOBCLK_SEL, 3'd6}; // TXBUF_EN = TRUE
    localparam BIAS_CFG        = 64'h0000040000001000;
    localparam integer CLK_COR_MIN_LAT_VAL = (PCIE_LANE >= 8) ? 27 : (PCIE_LANE > 1) ? 19 : 13;
    localparam integer CLK_COR_MAX_LAT_VAL = (PCIE_LANE >= 8) ? 29 : (PCIE_LANE > 1) ? 21 : 15;

    assign PIPE_PCLK      = PIPE_PCLK_IN;
    assign PIPE_PCLK_LOCK = PIPE_MMCM_LOCK_IN;

    // Synchronize PIPE_RESET_N into PIPE_PCLK_IN
    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg reset_n_reg1 = 1'b0;
    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg reset_n_reg2 = 1'b0;
    always @(posedge PIPE_PCLK_IN or negedge PIPE_RESET_N) begin
        if (!PIPE_RESET_N) begin
            reset_n_reg1 <= 1'b0;
            reset_n_reg2 <= 1'b0;
        end else begin
            reset_n_reg1 <= 1'b1;
            reset_n_reg2 <= reset_n_reg1;
        end
    end

    wire [PCIE_LANE-1:0] gt_cplllock;
    wire [PCIE_LANE-1:0] gt_txresetdone;
    wire [PCIE_LANE-1:0] gt_rxresetdone;
    wire [PCIE_LANE-1:0] gt_rxvalid;
    wire [PCIE_LANE-1:0] gt_phystatus;
    wire [PCIE_LANE-1:0] gt_txratedone;
    wire [PCIE_LANE-1:0] gt_rxratedone;
    wire [PCIE_LANE-1:0] gt_txoutclk;

    wire qpll_q116_outclk, qpll_q116_outrefclk, qpll_q116_lock;
    wire qpll_q115_outclk, qpll_q115_outrefclk, qpll_q115_lock;

    assign PIPE_TXOUTCLK_OUT = gt_txoutclk[0];
    assign dbg_cpll_lock     = gt_cplllock;
    assign dbg_qpll_lock     = {qpll_q115_lock, qpll_q116_lock};
    assign dbg_txresetdone   = gt_txresetdone;
    assign dbg_rxresetdone   = gt_rxresetdone;
    assign PIPE_EYESCANDATAERROR = {PCIE_LANE{1'b0}};

    // Synchronize reset status
    wire mmcm_lock_reg2;
    wire qpll_lock_reg2;
    wire all_resetdone_reg2;
    wire any_phystatus_reg2;
    reg  rst_qpllreset = 1'b0;
    reg  rst_gtreset   = 1'b0;
    reg  rst_userrdy   = 1'b0;

    wire qpll_lock_src = (PCIE_LANE > 4) ? (qpll_q116_lock && qpll_q115_lock) : 1'b1;
    wire q116_rdy      = (&gt_txresetdone[3:0]) && (&gt_rxresetdone[3:0]);
    wire q115_rdy      = (PCIE_LANE <= 4) ? 1'b1 : ((&gt_txresetdone[PCIE_LANE-1:4]) && (&gt_rxresetdone[PCIE_LANE-1:4]));
    wire resetdone_agg = q116_rdy && q115_rdy;

    two_beats #(.BEATS(2), .RSTVAL(0)) u_mmcm_b   (.clk(PIPE_PCLK_IN), .rst(!reset_n_reg2), .sig(PIPE_MMCM_LOCK_IN), .out(mmcm_lock_reg2));
    two_beats #(.BEATS(2), .RSTVAL(0)) u_qpll_b   (.clk(PIPE_PCLK_IN), .rst(!reset_n_reg2), .sig(qpll_lock_src),     .out(qpll_lock_reg2));
    two_beats #(.BEATS(2), .RSTVAL(0)) u_rstd_b   (.clk(PIPE_PCLK_IN), .rst(!reset_n_reg2), .sig(resetdone_agg),     .out(all_resetdone_reg2));
    two_beats #(.BEATS(2), .RSTVAL(0)) u_physt_b  (.clk(PIPE_PCLK_IN), .rst(!reset_n_reg2), .sig(gt_phystatus[0]),   .out(any_phystatus_reg2));

    // UG476-compliant Sequential GT Reset FSM (TXBUF_EN = TRUE):
    //   CFG_WAIT -> QPLLRESET (assert QPLLRESET+GTRESET) -> QPLLLOCK (release QPLLRESET, HOLD GTRESET until QPLLLOCK=1!)
    //   -> GTRESET (32 cyc with live QPLL clock, then release GTRESET) -> MMCM_LOCK -> RESETDONE -> IDLE.
    // 3-bit state + pre-registered 1-bit transition flags -> <= 2 LUT levels (>265 MHz on PIPE_PCLK_IN).
    localparam [2:0]
        FSM_IDLE      = 3'd0,
        FSM_CFG_WAIT  = 3'd1,
        FSM_GTRESET   = 3'd2,
        FSM_MMCM_LOCK = 3'd3,
        FSM_RESETDONE = 3'd4,
        FSM_QPLLRESET = 3'd5,
        FSM_QPLLLOCK  = 3'd6;

    reg [2:0]  fsm           = FSM_CFG_WAIT;
    reg [15:0] wait_cnt      = 16'd0;
    reg        wait_eq_63_q  = 1'b0;
    reg        wait_eq_31_q  = 1'b0;
    reg        wait_eq_max_q = 1'b0;
    reg        qpll_ok_q     = 1'b0;
    reg        mmcm_ok_q     = 1'b0;
    reg        rstdone_ok_q  = 1'b0;
    reg        wait_clr_q    = 1'b1;
    assign gt_reset_fsm = {2'b00, fsm};

    always @(posedge PIPE_PCLK_IN) begin
        if (!reset_n_reg2) begin
            fsm           <= FSM_CFG_WAIT;
            rst_qpllreset <= 1'b0;
            rst_gtreset   <= 1'b0;
            rst_userrdy   <= 1'b0;
            wait_cnt      <= 16'd0;
            wait_eq_63_q  <= 1'b0;
            wait_eq_31_q  <= 1'b0;
            wait_eq_max_q <= 1'b0;
            qpll_ok_q     <= 1'b0;
            mmcm_ok_q     <= 1'b0;
            rstdone_ok_q  <= 1'b0;
            wait_clr_q    <= 1'b1;
        end else begin
            if (wait_clr_q) begin
                wait_cnt      <= 16'd0;
                wait_eq_63_q  <= 1'b0;
                wait_eq_31_q  <= 1'b0;
                wait_eq_max_q <= 1'b0;
            end else begin
                wait_cnt      <= wait_cnt + 16'd1;
                wait_eq_63_q  <= (wait_cnt[6:0] == 7'd63);
                wait_eq_31_q  <= (wait_cnt[5:0] == 6'd31);
                wait_eq_max_q <= (wait_cnt[15:8] == 8'hFF);
            end
            qpll_ok_q    <= !wait_clr_q && (qpll_lock_reg2 || wait_eq_max_q);
            mmcm_ok_q    <= !wait_clr_q && mmcm_lock_reg2;
            rstdone_ok_q <= !wait_clr_q && ((all_resetdone_reg2 && !any_phystatus_reg2) || wait_eq_max_q);
            wait_clr_q   <= 1'b0;

            case (fsm)
                FSM_CFG_WAIT: begin
                    if (wait_eq_63_q && !wait_clr_q) begin
                        rst_qpllreset <= 1'b1;
                        rst_gtreset   <= 1'b1;
                        wait_clr_q    <= 1'b1;
                        fsm           <= FSM_QPLLRESET;
                    end
                end
                FSM_QPLLRESET: begin
                    if (wait_eq_31_q && !wait_clr_q) begin
                        rst_qpllreset <= 1'b0; // Release QPLLRESET; KEEP rst_gtreset=1 until QPLLLOCK!
                        wait_clr_q    <= 1'b1;
                        fsm           <= FSM_QPLLLOCK;
                    end
                end
                FSM_QPLLLOCK: begin
                    if (qpll_ok_q && !wait_clr_q) begin
                        wait_clr_q <= 1'b1;
                        fsm        <= FSM_GTRESET;
                    end
                end
                FSM_GTRESET: begin
                    if (wait_eq_31_q && !wait_clr_q) begin
                        rst_gtreset <= 1'b0; // QPLL is locked; now release GTTXRESET/GTRXRESET cleanly
                        wait_clr_q  <= 1'b1;
                        fsm         <= FSM_MMCM_LOCK;
                    end
                end
                FSM_MMCM_LOCK: begin
                    if (mmcm_ok_q && !wait_clr_q) begin
                        rst_userrdy <= 1'b1;
                        wait_clr_q  <= 1'b1;
                        fsm         <= FSM_RESETDONE;
                    end
                end
                FSM_RESETDONE: begin
                    if (rstdone_ok_q && !wait_clr_q) begin
                        wait_clr_q  <= 1'b1;
                        fsm         <= FSM_IDLE;
                    end
                end
                FSM_IDLE: begin
                    rst_qpllreset <= 1'b0;
                    rst_gtreset   <= 1'b0;
                    rst_userrdy   <= 1'b1;
                    wait_clr_q    <= 1'b1;
                end
                default: begin
                    wait_clr_q <= 1'b1;
                    fsm        <= FSM_CFG_WAIT;
                end
            endcase
        end
    end

    reg rst_idle_q = 1'b0;
    always @(posedge PIPE_PCLK_IN) rst_idle_q <= reset_n_reg2 && (fsm == FSM_IDLE);
    wire rst_idle = rst_idle_q;
    // Separate Q116 (2-beat) and Q115 (3-beat) synchronizers so Yosys cannot merge them across Quads
    // -> eliminates 53-row vertical routing delay on PIPE_PCLK_IN (>300 MHz).
    wire rst_idle_q116;
    wire rst_idle_q115;
    two_beats #(.BEATS(2), .RSTVAL(0)) u_idle_b     (.clk(PIPE_RXUSRCLK_IN), .rst(!reset_n_reg2), .sig(rst_idle), .out(rst_idle_q116));
    two_beats #(.BEATS(3), .RSTVAL(0)) u_idle_b_115 (.clk(PIPE_RXUSRCLK_IN), .rst(!reset_n_reg2), .sig(rst_idle), .out(rst_idle_q115));

    // Unified Gen1<->Gen2 rate-change handshake (TXBUF_EN=TRUE, placed near PCIE_2_1 for >=280 MHz):
    // Masks premature PHYSTATUS across all 8 lanes until Lane 0 reports TXRATEDONE + RXRATEDONE + PHYSTATUS
    // plus an 8-cycle guard window so all 8 lanes (Quad 116 + Quad 115) settle cleanly, then emits a
    // clean 1-cycle PIPE_PHYSTATUS pulse to PCIE_2_1 (1024-cycle safety timeout prevents deadlock).
    wire pipe_rate_reg2;
    two_beats #(.BEATS(3), .RSTVAL(0)) u_rate_b (.clk(PIPE_PCLK_IN), .rst(!reset_n_reg2), .sig(PIPE_RATE[0]), .out(pipe_rate_reg2));
    reg       pipe_rate_reg3  = 1'b0;
    reg       pipe_rate_reg4  = 1'b0;
    reg       rate_idle_q     = 1'b1;
    reg       rate_done_q     = 1'b0;
    reg       txrd_seen_q     = 1'b0;
    reg       rxrd_seen_q     = 1'b0;
    reg       phys_seen_q     = 1'b0;
    reg       rate_all_seen_q = 1'b0;
    reg [3:0] rate_guard_q    = 4'd0;
    reg [9:0] rate_to_q       = 10'd0;
    reg       rate_to_done_q  = 1'b0;
    reg       rate_chg_tog_q  = 1'b0;
    reg       rate_done_tog_q = 1'b0;

    always @(posedge PIPE_PCLK_IN) begin
        if (!reset_n_reg2 || !rst_idle_q) begin
            pipe_rate_reg3  <= 1'b0;
            pipe_rate_reg4  <= 1'b0;
            rate_idle_q     <= 1'b1;
            rate_done_q     <= 1'b0;
            txrd_seen_q     <= 1'b0;
            rxrd_seen_q     <= 1'b0;
            phys_seen_q     <= 1'b0;
            rate_all_seen_q <= 1'b0;
            rate_guard_q    <= 4'd0;
            rate_to_q       <= 10'd0;
            rate_to_done_q  <= 1'b0;
        end else begin
            pipe_rate_reg3 <= pipe_rate_reg2;
            pipe_rate_reg4 <= pipe_rate_reg3;
            rate_done_q    <= 1'b0;

            if (pipe_rate_reg2 != pipe_rate_reg3) begin
                rate_idle_q     <= 1'b0;
                txrd_seen_q     <= 1'b0;
                rxrd_seen_q     <= 1'b0;
                phys_seen_q     <= 1'b0;
                rate_all_seen_q <= 1'b0;
                rate_guard_q    <= 4'd0;
                rate_to_q       <= 10'd0;
                rate_to_done_q  <= 1'b0;
                rate_chg_tog_q  <= ~rate_chg_tog_q;
            end else if (!rate_idle_q) begin
                rate_to_q       <= rate_to_q + 10'd1;
                rate_to_done_q  <= (rate_to_q[9:4] == 6'h3F);
                if (gt_txratedone[0]) txrd_seen_q <= 1'b1;
                if (gt_rxratedone[0]) rxrd_seen_q <= 1'b1;
                if (gt_phystatus[0])  phys_seen_q <= 1'b1;
                if (txrd_seen_q && rxrd_seen_q && phys_seen_q)
                    rate_all_seen_q <= 1'b1;
                if (rate_all_seen_q)
                    rate_guard_q <= rate_guard_q + 4'd1;
                if (rate_guard_q[3] || rate_to_done_q) begin
                    rate_idle_q     <= 1'b1;
                    rate_done_q     <= 1'b1;
                    rate_done_tog_q <= ~rate_done_tog_q;
                end
            end
        end
    end
    // rate_chg_tog_q / rate_done_tog_q internal in Rung 5 v2

    reg user_oobclk = 1'b0;
    always @(posedge PIPE_OOBCLK_IN) user_oobclk <= ~user_oobclk;

    // Quad 116 GTXE2_COMMON (Bank 116, J8/J7 MGTREFCLK0)
    (* LOC = "GTXE2_COMMON_X0Y5" *)
    GTXE2_COMMON #(
        .SIM_QPLLREFCLK_SEL       (3'b001),
        .SIM_RESET_SPEEDUP        (PCIE_SIM_SPEEDUP),
        .SIM_VERSION              (PCIE_USE_MODE),
        .QPLL_CFG                 (27'h0680181), // Upper Band (9.8-12.5 GHz), bit 6 = 0
        .QPLL_COARSE_FREQ_OVRD    (6'b010000),
        .QPLL_COARSE_FREQ_OVRD_EN (1'd0),
        .QPLL_CP                  (10'h01F),
        .QPLL_CP_MONITOR_EN       (1'd0),
        .QPLL_DMONITOR_SEL        (1'd0),
        .QPLL_FBDIV               (10'b0101110000), // UG476 Table 2-16: N=100 -> 10.0 GHz
        .QPLL_FBDIV_MONITOR_EN    (1'd0),
        .QPLL_FBDIV_RATIO         (1'd1),
        .QPLL_LOCK_CFG            (16'h21E8),
        .QPLL_LPF                 (4'hF),
        .QPLL_REFCLK_DIV          (1),
        .BIAS_CFG                 (BIAS_CFG)
    ) gtxe2_common_q116 (
        .GTREFCLK0        (PIPE_CLK),
        .QPLLLOCKDETCLK   (1'b0),
        .QPLLLOCKEN       (1'd1),
        .QPLLREFCLKSEL    (3'd1), // GTREFCLK0
        .QPLLRSVD1        (16'd0),
        .QPLLRSVD2        (5'b11111),
        .QPLLOUTCLK       (qpll_q116_outclk),
        .QPLLOUTREFCLK    (qpll_q116_outrefclk),
        .QPLLLOCK         (qpll_q116_lock),
        .QPLLFBCLKLOST    (),
        .QPLLREFCLKLOST   (),
        .QPLLDMONITOR     (),
        .QPLLPD           (1'd0),
        .QPLLRESET        (rst_qpllreset),
        .QPLLOUTRESET     (1'd0),
        .DRPCLK           (1'b0),
        .DRPADDR          (8'd0),
        .DRPEN            (1'd0),
        .DRPDI            (16'd0),
        .DRPWE            (1'd0),
        .DRPDO            (),
        .DRPRDY           (),
        .BGBYPASSB        (1'd1),
        .BGMONITORENB     (1'd1),
        .BGPDB            (1'd1),
        .BGRCALOVRD       (5'd31),
        .PMARSVD          (8'd0),
        .RCALENB          (1'd1),
        .REFCLKOUTMONITOR ()
    );

    // Quad 115 GTXE2_COMMON (Bank 115, fed via fuzzed GTGREFCLK from 100 MHz BUFG -> QPLL 10.0 GHz)
    generate
    if (PCIE_LANE > 4) begin : g_q115_common
        (* LOC = "GTXE2_COMMON_X0Y4" *)
        GTXE2_COMMON #(
            .SIM_QPLLREFCLK_SEL       (3'b111),
            .SIM_RESET_SPEEDUP        (PCIE_SIM_SPEEDUP),
            .SIM_VERSION              (PCIE_USE_MODE),
            .QPLL_CFG                 (27'h0680181), // Upper Band (9.8-12.5 GHz), bit 6 = 0
            .QPLL_COARSE_FREQ_OVRD    (6'b010000),
            .QPLL_COARSE_FREQ_OVRD_EN (1'd0),
            .QPLL_CP                  (10'h01F),
            .QPLL_CP_MONITOR_EN       (1'd0),
            .QPLL_DMONITOR_SEL        (1'd0),
            .QPLL_FBDIV               (10'b0101110000), // UG476 Table 2-16: N=100 -> 10.0 GHz
            .QPLL_FBDIV_MONITOR_EN    (1'd0),
            .QPLL_FBDIV_RATIO         (1'd1),
            .QPLL_LOCK_CFG            (16'h21E8),
            .QPLL_LPF                 (4'hF),
            .QPLL_REFCLK_DIV          (1),
            .BIAS_CFG                 (BIAS_CFG)
        ) gtxe2_common_q115 (
            .GTREFCLK0        (PIPE_CLK_BUFG), // pack_gt_xc7 renames BUFG->GTREFCLK0 to GTGREFCLK + segbit 30_1421
            .QPLLLOCKDETCLK   (1'b0),
            .QPLLLOCKEN       (1'd1),
            .QPLLREFCLKSEL    (3'b111), // GTGREFCLK
            .QPLLRSVD1        (16'd0),
            .QPLLRSVD2        (5'b11111),
            .QPLLOUTCLK       (qpll_q115_outclk),
            .QPLLOUTREFCLK    (qpll_q115_outrefclk),
            .QPLLLOCK         (qpll_q115_lock),
            .QPLLFBCLKLOST    (),
            .QPLLREFCLKLOST   (),
            .QPLLDMONITOR     (),
            .QPLLPD           (1'd0),
            .QPLLRESET        (rst_qpllreset),
            .QPLLOUTRESET     (1'd0),
            .DRPCLK           (1'b0),
            .DRPADDR          (8'd0),
            .DRPEN            (1'd0),
            .DRPDI            (16'd0),
            .DRPWE            (1'd0),
            .DRPDO            (),
            .DRPRDY           (),
            .BGBYPASSB        (1'd1),
            .BGMONITORENB     (1'd1),
            .BGPDB            (1'd1),
            .BGRCALOVRD       (5'd31),
            .PMARSVD          (8'd0),
            .RCALENB          (1'd1),
            .REFCLKOUTMONITOR ()
        );
    end else begin : g_no_q115
        assign qpll_q115_outclk    = 1'b0;
        assign qpll_q115_outrefclk = 1'b0;
        assign qpll_q115_lock      = 1'b0;
    end
    endgenerate

    // Channel bonding daisy-chain wires
    wire [4:0] chbond [0:PCIE_LANE];
    assign chbond[0] = 5'd0;

    genvar gi;
    generate
    for (gi = 0; gi < PCIE_LANE; gi = gi + 1) begin : g_lane
        localparam integer IS_Q115 = (gi >= 4) ? 1 : 0;
        localparam integer LANE_OUT_DIV = IS_Q115 ? 4 : 2;
        localparam [1:0]   LANE_SYSCLK  = IS_Q115 ? 2'd3 : 2'd0; // Q115: QPLL(10GHz); Q116: CPLL(2.5GHz)
        localparam [2:0]   LANE_CHBOND_LVL = (PCIE_LANE == 1) ? 3'd0 : (PCIE_LANE - 1 - gi);

        // Per-lane RXVALID debounce (local to each GTX channel; PIPE_RXVALID is still gated by lane_rst_idle)
        wire lane_rst_idle = IS_Q115 ? rst_idle_q115 : rst_idle_q116;
        reg [4:0] rxvalid_cnt = 5'h0;
        always @(posedge PIPE_RXUSRCLK_IN) begin
            if (gt_rxvalid[gi])
                rxvalid_cnt <= rxvalid_cnt[4] ? 5'h10 : (rxvalid_cnt + 5'h1);
            else
                rxvalid_cnt <= 5'h0;
        end
        assign PIPE_RXVALID[gi]       = lane_rst_idle && rxvalid_cnt[4];
        assign PIPE_PHYSTATUS[gi]     = !lane_rst_idle || (rate_idle_q && gt_phystatus[gi]) || rate_done_q;
        assign PIPE_PHYSTATUS_RST[gi] = !lane_rst_idle;

        wire [63:0] rxdata_64;
        wire [7:0]  rxcharisk_8;
        assign PIPE_RXDATA[gi*32 +: 32] = rxdata_64[31:0];
        assign PIPE_RXDATAK[gi*4 +: 4]  = rxcharisk_8[3:0];

        // Rate code (UG476): 3'd0 = use TXOUT_DIV/RXOUT_DIV attribute (Q116=/2, Q115=/4 -> 2.5 GT/s Gen1)
        //                    Gen2: CPLL(Q116)=3'd1 (/1 -> 5.0 GT/s), QPLL(Q115)=3'd2 (/2 -> 5.0 GT/s)
        wire [2:0] lane_rate = pipe_rate_reg4 ? (IS_Q115 ? 3'd2 : 3'd1) : 3'd0;

        GTXE2_CHANNEL #(
            .SIM_CPLLREFCLK_SEL             (3'b001),
            .SIM_RESET_SPEEDUP              (PCIE_SIM_SPEEDUP),
            .SIM_RECEIVER_DETECT_PASS       ("TRUE"),
            .SIM_TX_EIDLE_DRIVE_LEVEL       (PCIE_SIM_TX_EIDLE_DRIVE_LEVEL),
            .SIM_VERSION                    (PCIE_USE_MODE),
            .CPLL_REFCLK_DIV                (CPLL_REFCLK_DIV),
            .CPLL_FBDIV_45                  (CPLL_FBDIV_45),
            .CPLL_FBDIV                     (CPLL_FBDIV),
            .CPLL_CFG                       (CPLL_CFG),
            .CPLL_INIT_CFG                  (24'h00001E),
            .CPLL_LOCK_CFG                  (16'h01E8),
            .TXOUT_DIV                      (LANE_OUT_DIV),
            .RXOUT_DIV                      (LANE_OUT_DIV),
            .TX_CLK25_DIV                   (CLK25_DIV),
            .RX_CLK25_DIV                   (CLK25_DIV),
            .TX_CLKMUX_PD                   (CLKMUX_PD),
            .RX_CLKMUX_PD                   (CLKMUX_PD),
            .TX_XCLK_SEL                    ("TXOUT"),
            .RX_XCLK_SEL                    ("RXREC"),
            .OUTREFCLK_SEL_INV              (2'b11),
            .TXPCSRESET_TIME                (5'b00001),
            .RXPCSRESET_TIME                (5'b00001),
            .TXPMARESET_TIME                (5'b00011),
            .RXPMARESET_TIME                (5'b00011),
            .RXISCANRESET_TIME              (5'b00001),
            .TX_DATA_WIDTH                  (20),
            .TX_INT_DATAWIDTH               (0),
            .RX_DATA_WIDTH                  (20),
            .RX_INT_DATAWIDTH               (0),
            .TX_RXDETECT_CFG                (TX_RXDETECT_CFG),
            .TX_RXDETECT_REF                (TX_RXDETECT_REF),
            .RX_CM_SEL                      (2'd3),
            .RX_CM_TRIM                     (3'b010),
            .TX_EIDLE_ASSERT_DELAY          (PCIE_TX_EIDLE_ASSERT_DELAY),
            .TX_EIDLE_DEASSERT_DELAY        (3'b100),
            .PD_TRANS_TIME_FROM_P2          (12'h03C),
            .PD_TRANS_TIME_NONE_P2          (8'h09),
            .PD_TRANS_TIME_TO_P2            (8'h64),
            .TRANS_TIME_RATE                (8'h0E),
            .TX_DRIVE_MODE                  ("PIPE"),
            .TX_DEEMPH0                     (5'b10100),
            .TX_DEEMPH1                     (5'b01011),
            .TX_MARGIN_FULL_0               (7'b1001111),
            .TX_MARGIN_FULL_1               (7'b1001110),
            .TX_MARGIN_FULL_2               (7'b1001101),
            .TX_MARGIN_FULL_3               (7'b1001100),
            .TX_MARGIN_FULL_4               (7'b1000011),
            .TX_MARGIN_LOW_0                (7'b1000101),
            .TX_MARGIN_LOW_1                (7'b1000110),
            .TX_MARGIN_LOW_2                (7'b1000011),
            .TX_MARGIN_LOW_3                (7'b1000010),
            .TX_MARGIN_LOW_4                (7'b1000000),
            .TX_MAINCURSOR_SEL              (1'b0),
            .TX_PREDRIVER_MODE              (1'b0),
            .TX_QPI_STATUS_EN               (1'b0),
            .RX_SIG_VALID_DLY               (4),
            .PCS_PCIE_EN                    ("TRUE"),
            .PCS_RSVD_ATTR                  (PCS_RSVD_ATTR),
            .PMA_RSV                        (32'h00018480),
            .PMA_RSV2                       (16'h2050),
            .RX_BIAS_CFG                    (12'b000000000100),
            .TERM_RCAL_CFG                  (5'b10000),
            .TERM_RCAL_OVRD                 (1'b0),
            .RXCDR_CFG                      (RXCDR_CFG_GTX),
            .RXCDR_LOCK_CFG                 (6'b010101),
            .RXCDR_HOLD_DURING_EIDLE        (1'd1),
            .RXCDR_FR_RESET_ON_EIDLE        (1'd0),
            .RXCDR_PH_RESET_ON_EIDLE        (1'd0),
            .RXCDRFREQRESET_TIME            (5'b00001),
            .RXCDRPHRESET_TIME              (5'b00001),
            .RXLPM_HF_CFG                   (14'h00F0),
            .RXLPM_LF_CFG                   (14'h00F0),
            .RX_DFE_GAIN_CFG                (23'h020FEA),
            .RX_DFE_H2_CFG                  (12'b000000000000),
            .RX_DFE_H3_CFG                  (12'b000001000000),
            .RX_DFE_H4_CFG                  (11'b00011110000),
            .RX_DFE_H5_CFG                  (11'b00011110000),
            .RX_DFE_KL_CFG                  (13'b0000011111110),
            .RX_DFE_KL_CFG2                 (32'h3290D86C),
            .RX_DFE_LPM_CFG                 (16'h0954),
            .RX_DFE_LPM_HOLD_DURING_EIDLE   (1'd1),
            .RX_DFE_UT_CFG                  (17'b10001111000000000),
            .RX_DFE_VP_CFG                  (17'b00011111100000011),
            .RX_DFE_XYD_CFG                 (13'h0000),
            .RX_OS_CFG                      (13'h0080),
            .ES_EYE_SCAN_EN                 ("FALSE"),
            .ES_HORZ_OFFSET                 (12'd0),
            .TXBUF_EN                       ("TRUE"),
            .TXBUF_RESET_ON_RATE_CHANGE     ("TRUE"),
            .RXBUF_EN                       ("TRUE"),
            .RX_BUFFER_CFG                  (6'd0),
            .RX_DEFER_RESET_BUF_EN          ("TRUE"),
            .RXBUF_ADDR_MODE                ("FULL"),
            .RXBUF_EIDLE_HI_CNT             (4'd4),
            .RXBUF_EIDLE_LO_CNT             (4'd0),
            .RXBUF_RESET_ON_CB_CHANGE       ("TRUE"),
            .RXBUF_RESET_ON_COMMAALIGN      ("FALSE"),
            .RXBUF_RESET_ON_EIDLE           ("TRUE"),
            .RXBUF_RESET_ON_RATE_CHANGE     ("TRUE"),
            .RXBUF_THRESH_OVRD              ("FALSE"),
            .RXBUF_THRESH_OVFLW             (61),
            .RXBUF_THRESH_UNDFLW            (4),
            .RXBUFRESET_TIME                (5'b00001),
            .TXPH_CFG                       (16'h0780),
            .TXPH_MONITOR_SEL               (5'd0),
            .TXDLY_CFG                      (16'h001F),
            .TXDLY_LCFG                     (9'h030),
            .RXDFELPMRESET_TIME             (7'b0001111),
            .RXPH_CFG                       (24'd0),
            .RXPH_MONITOR_SEL               (5'd0),
            .RXPHDLY_CFG                    (24'h004020),
            .RXDLY_CFG                      (16'h001F),
            .RXDLY_LCFG                     (9'h030),
            .RXDLY_TAP_CFG                  (16'd0),
            .RX_DDI_SEL                     (6'd0),
            .ALIGN_COMMA_DOUBLE             ("FALSE"),
            .ALIGN_COMMA_ENABLE             (10'b1111111111),
            .ALIGN_COMMA_WORD               (1),
            .ALIGN_MCOMMA_DET               ("TRUE"),
            .ALIGN_MCOMMA_VALUE             (10'b1010000011),
            .ALIGN_PCOMMA_DET               ("TRUE"),
            .ALIGN_PCOMMA_VALUE             (10'b0101111100),
            .DEC_MCOMMA_DETECT              ("TRUE"),
            .DEC_PCOMMA_DETECT              ("TRUE"),
            .DEC_VALID_COMMA_ONLY           ("FALSE"),
            .SHOW_REALIGN_COMMA             ("FALSE"),
            .RXSLIDE_AUTO_WAIT              (7),
            .RXSLIDE_MODE                   ("PMA"),
            .CHAN_BOND_KEEP_ALIGN           ("TRUE"),
            .CHAN_BOND_MAX_SKEW             (7),
            .CHAN_BOND_SEQ_LEN              (4),
            .CHAN_BOND_SEQ_1_ENABLE         (4'b1111),
            .CHAN_BOND_SEQ_1_1              (10'b0001001010),
            .CHAN_BOND_SEQ_1_2              (10'b0001001010),
            .CHAN_BOND_SEQ_1_3              (10'b0001001010),
            .CHAN_BOND_SEQ_1_4              (10'b0110111100),
            .CHAN_BOND_SEQ_2_USE            ("TRUE"),
            .CHAN_BOND_SEQ_2_ENABLE         (4'b1111),
            .CHAN_BOND_SEQ_2_1              (10'b0001000101),
            .CHAN_BOND_SEQ_2_2              (10'b0001000101),
            .CHAN_BOND_SEQ_2_3              (10'b0001000101),
            .CHAN_BOND_SEQ_2_4              (10'b0110111100),
            .FTS_DESKEW_SEQ_ENABLE          (4'b1111),
            .FTS_LANE_DESKEW_EN             ("TRUE"),
            .FTS_LANE_DESKEW_CFG            (4'b1111),
            .CBCC_DATA_SOURCE_SEL           ("DECODED"),
            .CLK_CORRECT_USE                ("TRUE"),
            .CLK_COR_KEEP_IDLE              ("TRUE"),
            .CLK_COR_MAX_LAT                (CLK_COR_MAX_LAT_VAL),
            .CLK_COR_MIN_LAT                (CLK_COR_MIN_LAT_VAL),
            .CLK_COR_PRECEDENCE             ("TRUE"),
            .CLK_COR_REPEAT_WAIT            (0),
            .CLK_COR_SEQ_LEN                (1),
            .CLK_COR_SEQ_1_ENABLE           (4'b1111),
            .CLK_COR_SEQ_1_1                (10'b0100011100),
            .CLK_COR_SEQ_1_2                (10'b0000000000),
            .CLK_COR_SEQ_1_3                (10'b0000000000),
            .CLK_COR_SEQ_1_4                (10'b0000000000),
            .CLK_COR_SEQ_2_ENABLE           (4'b0000),
            .CLK_COR_SEQ_2_USE              ("FALSE"),
            .CLK_COR_SEQ_2_1                (10'b0000000000),
            .CLK_COR_SEQ_2_2                (10'b0000000000),
            .CLK_COR_SEQ_2_3                (10'b0000000000),
            .CLK_COR_SEQ_2_4                (10'b0000000000),
            .RX_DISPERR_SEQ_MATCH           ("TRUE"),
            .GEARBOX_MODE                   (3'd0),
            .TXGEARBOX_EN                   ("FALSE"),
            .RXGEARBOX_EN                   ("FALSE"),
            .RXPRBS_ERR_LOOPBACK            (1'd0),
            .TX_LOOPBACK_DRIVE_HIZ          ("FALSE"),
            .RXOOB_CFG                      (7'b0000110),
            .DMONITOR_CFG                   (24'h000B01),
            .RX_DEBUG_CFG                   (12'd0),
            .TST_RSV                        (32'd0),
            .UCODEER_CLR                    (1'd0),
            .SAS_MAX_COM                    (7'd64),
            .SAS_MIN_COM                    (6'd36),
            .SATA_BURST_SEQ_LEN             (4'b111),
            .SATA_BURST_VAL                 (3'd4),
            .SATA_EIDLE_VAL                 (3'd4),
            .SATA_MAX_BURST                 (4'd8),
            .SATA_MAX_INIT                  (5'd21),
            .SATA_MAX_WAKE                  (3'd7),
            .SATA_MIN_BURST                 (3'd4),
            .SATA_MIN_INIT                  (4'd12),
            .SATA_MIN_WAKE                  (3'd4),
            .ES_CONTROL                     (1'd0),
            .ES_ERRDET_EN                   ("FALSE"),
            .ES_PMA_CFG                     (1'd0),
            .ES_PRESCALE                    (1'd0),
            .ES_QUALIFIER                   (1'd0),
            .ES_QUAL_MASK                   (1'd0),
            .ES_SDATA_MASK                  (1'd0),
            .ES_VERT_OFFSET                 (1'd0)
        ) gtxe2_channel_i (
            .GTGREFCLK                      (1'd0),
            .GTREFCLK0                      (IS_Q115 ? 1'd0 : PIPE_CLK),
            .GTREFCLK1                      (1'd0),
            .GTNORTHREFCLK0                 (1'd0),
            .GTNORTHREFCLK1                 (1'd0),
            .GTSOUTHREFCLK0                 (1'd0),
            .GTSOUTHREFCLK1                 (1'd0),
            .QPLLCLK                        (IS_Q115 ? qpll_q115_outclk    : qpll_q116_outclk),
            .QPLLREFCLK                     (IS_Q115 ? qpll_q115_outrefclk : qpll_q116_outrefclk),
            .TXUSRCLK                       (PIPE_PCLK_IN),
            .RXUSRCLK                       (PIPE_RXUSRCLK_IN),
            .TXUSRCLK2                      (PIPE_PCLK_IN),
            .RXUSRCLK2                      (PIPE_RXUSRCLK_IN),
            .TXSYSCLKSEL                    (LANE_SYSCLK),
            .RXSYSCLKSEL                    (LANE_SYSCLK),
            .TXOUTCLKSEL                    (3'd3),
            .RXOUTCLKSEL                    (3'b0),
            .CPLLREFCLKSEL                  (3'd1),
            .CPLLLOCKDETCLK                 (1'd0),
            .CPLLLOCKEN                     (1'd1),
            .CLKRSVD                        ({2'd0, 1'b0, user_oobclk}),
            .CPLLLOCK                       (gt_cplllock[gi]),
            .TXOUTCLK                       (gt_txoutclk[gi]),
            .RXOUTCLK                       (),
            .TXOUTCLKFABRIC                 (),
            .RXOUTCLKFABRIC                 (),
            .TXOUTCLKPCS                    (),
            .RXOUTCLKPCS                    (),
            .RXCDRLOCK                      (),
            .CPLLPD                         (IS_Q115 ? 1'b1 : 1'b0),
            .CPLLRESET                      (1'b0),
            .TXUSERRDY                      (rst_userrdy),
            .RXUSERRDY                      (rst_userrdy),
            .CFGRESET                       (1'd0),
            .GTRESETSEL                     (1'd0),
            .RESETOVRD                      (1'd0),
            .GTTXRESET                      (rst_gtreset),
            .GTRXRESET                      (rst_gtreset),
            .TXRESETDONE                    (gt_txresetdone[gi]),
            .RXRESETDONE                    (gt_rxresetdone[gi]),
            .RXDFELPMRESET                  (1'd0),
            .TXDATA                         ({32'd0, PIPE_TXDATA[gi*32 +: 32]}),
            .TXCHARISK                      ({4'd0, PIPE_TXDATAK[gi*4 +: 4]}),
            .GTXTXP                         (PIPE_TXP[gi]),
            .GTXTXN                         (PIPE_TXN[gi]),
            .GTXRXP                         (PIPE_RXP[gi]),
            .GTXRXN                         (PIPE_RXN[gi]),
            .RXDATA                         (rxdata_64),
            .RXCHARISK                      (rxcharisk_8),
            .TXDETECTRX                     (PIPE_TXDETECTRX),
            .TXPDELECIDLEMODE               (1'd0),
            .RXELECIDLEMODE                 (2'd0),
            .TXELECIDLE                     (PIPE_TXELECIDLE[gi]),
            .TXCHARDISPMODE                 ({7'd0, PIPE_TXCOMPLIANCE[gi]}),
            .TXCHARDISPVAL                  (8'd0),
            .TXPOLARITY                     (1'b0),
            .RXPOLARITY                     (PIPE_RXPOLARITY[gi]),
            .TXPD                           (PIPE_POWERDOWN[gi*2 +: 2]),
            .RXPD                           (PIPE_POWERDOWN[gi*2 +: 2]),
            .TXRATE                         (lane_rate),
            .RXRATE                         (lane_rate),
            .TXMARGIN                       (PIPE_TXMARGIN),
            .TXSWING                        (PIPE_TXSWING),
            .TXDEEMPH                       (PIPE_TXDEEMPH[gi]),
            .TXINHIBIT                      (1'b0),
            .TXBUFDIFFCTRL                  (3'd4),
            .TXDIFFCTRL                     (4'b1100),
            .TXPRECURSOR                    (5'd0),
            .TXPRECURSORINV                 (1'd0),
            .TXMAINCURSOR                   (7'd0),
            .TXPOSTCURSOR                   (5'd0),
            .TXPOSTCURSORINV                (1'd0),
            .RXLPMEN                        (1'd1),
            .RXDFEXYDEN                     (1'd0),
            .RXVALID                        (gt_rxvalid[gi]),
            .PHYSTATUS                      (gt_phystatus[gi]),
            .RXELECIDLE                     (PIPE_RXELECIDLE[gi]),
            .RXSTATUS                       (PIPE_RXSTATUS[gi*3 +: 3]),
            .TXRATEDONE                     (gt_txratedone[gi]),
            .RXRATEDONE                     (gt_rxratedone[gi]),
            .DRPCLK                         (1'b0),
            .DRPADDR                        (9'd0),
            .DRPEN                          (1'b0),
            .DRPDI                          (16'd0),
            .DRPWE                          (1'b0),
            .DRPDO                          (),
            .DRPRDY                         (),
            .TXPMARESET                     (1'b0),
            .RXPMARESET                     (1'b0),
            .GTRSVD                         (16'd0),
            .TXPCSRESET                     (1'b0),
            .RXPCSRESET                     (1'b0),
            .PCSRSVDIN                      (16'd0),
            .PCSRSVDOUT                     (),
            .RXCDRRESET                     (1'b0),
            .RXCDRFREQRESET                 (1'b0),
            .RXCDRHOLD                      (1'b0),
            .RXCDROVRDEN                    (1'd0),
            .EYESCANRESET                   (1'b0),
            .EYESCANMODE                    (1'd0),
            .EYESCANTRIGGER                 (1'b0),
            .EYESCANDATAERROR               (),
            .TXBUFSTATUS                    (),
            .RXBUFRESET                     (1'b0),
            .RXBUFSTATUS                    (),
            .TXPHDLYRESET                   (1'b0),
            .TXPHDLYTSTCLK                  (1'd0),
            .TXPHALIGN                      (1'b0),
            .TXPHALIGNEN                    (1'b0),
            .TXPHDLYPD                      (1'd0),
            .TXPHINIT                       (1'b0),
            .TXPHOVRDEN                     (1'd0),
            .TXDLYBYPASS                    (1'b1),
            .TXDLYSRESET                    (1'b0),
            .TXDLYEN                        (1'b0),
            .TXDLYOVRDEN                    (1'd0),
            .TXDLYHOLD                      (1'd0),
            .TXDLYUPDOWN                    (1'd0),
            .TXPHALIGNDONE                  (),
            .TXPHINITDONE                   (),
            .TXDLYSRESETDONE                (),
            .RXPHDLYRESET                   (1'd0),
            .RXPHALIGN                      (1'b0),
            .RXPHALIGNEN                    (1'b0),
            .RXPHDLYPD                      (1'd0),
            .RXPHOVRDEN                     (1'd0),
            .RXDLYBYPASS                    (1'b1),
            .RXDLYSRESET                    (1'b0),
            .RXDLYEN                        (1'b0),
            .RXDLYOVRDEN                    (1'd0),
            .RXDDIEN                        (1'b0),
            .RXPHALIGNDONE                  (),
            .RXPHMONITOR                    (),
            .RXPHSLIPMONITOR                (),
            .RXDLYSRESETDONE                (),
            .RXCOMMADETEN                   (1'd1),
            .RXMCOMMAALIGNEN                (1'd1),
            .RXPCOMMAALIGNEN                (1'd1),
            .RXSLIDE                        (1'b0),
            .RXCOMMADET                     (),
            .RXCHARISCOMMA                  (),
            .RXBYTEISALIGNED                (),
            .RXBYTEREALIGN                  (),
            .RXCHBONDEN                     (PCIE_LANE > 1 ? 1'b1 : 1'b0),
            .RXCHBONDI                      (chbond[gi]),
            .RXCHBONDLEVEL                  (LANE_CHBOND_LVL),
            .RXCHBONDMASTER                 ((PCIE_LANE > 1 && gi == 0) ? 1'b1 : 1'b0),
            .RXCHBONDSLAVE                  ((PCIE_LANE > 1 && gi != 0) ? 1'b1 : 1'b0),
            .RXCHANBONDSEQ                  (),
            .RXCHANISALIGNED                (PIPE_RXCHANISALIGNED[gi]),
            .RXCHANREALIGN                  (),
            .RXCHBONDO                      (chbond[gi+1]),
            .RXCLKCORCNT                    (),
            .TX8B10BBYPASS                  (8'd0),
            .TX8B10BEN                      (1'b1),
            .RX8B10BEN                      (1'b1),
            .RXDISPERR                      (),
            .RXNOTINTABLE                   (),
            .TXHEADER                       (3'd0),
            .TXSEQUENCE                     (7'd0),
            .TXSTARTSEQ                     (1'd0),
            .RXGEARBOXSLIP                  (1'd0),
            .TXGEARBOXREADY                 (),
            .RXDATAVALID                    (),
            .RXHEADER                       (),
            .RXHEADERVALID                  (),
            .RXSTARTOFSEQ                   (),
            .TXPRBSSEL                      (3'd0),
            .RXPRBSSEL                      (3'd0),
            .TXPRBSFORCEERR                 (1'b0),
            .RXPRBSCNTRESET                 (1'b0),
            .LOOPBACK                       (3'd0),
            .RXPRBSERR                      (),
            .TXCOMINIT                      (1'd0),
            .TXCOMSAS                       (1'd0),
            .TXCOMWAKE                      (1'd0),
            .RXOOBRESET                     (1'd0),
            .TXCOMFINISH                    (),
            .RXCOMINITDET                   (),
            .RXCOMSASDET                    (),
            .RXCOMWAKEDET                   (),
            .SETERRSTATUS                   (1'd0),
            .TXDIFFPD                       (1'd0),
            .TXPISOPD                       (1'd0),
            .TSTIN                          (20'hFFFFF),
            .DMONITOROUT                    ()
        );
    end
    endgenerate
endmodule
module two_beats #(
    parameter BEATS = 2,
    parameter RSTVAL = 0,
    parameter WIDTH = 1
)(
    input clk,
    input rst,
    input [WIDTH-1:0]sig,
    output reg [WIDTH-1:0]out
);
    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg [WIDTH-1:0]r0;
    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg [WIDTH-1:0]r1;
    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg [WIDTH-1:0]r2;
    always @(posedge clk) begin
        r0 <= sig;
        r1 <= r0;
        r2 <= r1;
        if (rst) out <= RSTVAL;
        else out <= BEATS == 3 ? r2 : r1;
    end
endmodule
