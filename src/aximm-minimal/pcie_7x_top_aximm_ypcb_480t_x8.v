// SPDX-License-Identifier: CERN-OHL-P
// Minimal Kintex-7 PCIe Gen2 x8 (128-bit @ 250 MHz) BAR0 CSR example for YPCB-00338 (XC7K480T).
`timescale 1ns / 1ps

module pcie_7x_top_aximm_ypcb_480t_x8 (
    output [7:0] pci_exp_txp,
    output [7:0] pci_exp_txn,
    input  [7:0] pci_exp_rxp,
    input  [7:0] pci_exp_rxn,

    input        sys_clk_p,
    input        sys_clk_n,
    input        sys_rst_n,

    input        clk_50,
    output [2:0] led
);
    wire sys_clk;
    wire sys_rst_n_c;
    wire clk50_buf;

    IBUFDS_GTE2 refclk_ibuf (
        .O     (sys_clk),
        .ODIV2 (),
        .I     (sys_clk_p),
        .CEB   (1'b0),
        .IB    (sys_clk_n)
    );
    IBUF sys_reset_n_ibuf (.O(sys_rst_n_c), .I(sys_rst_n));
    BUFG clk50_bufg (.I(clk_50), .O(clk50_buf));

    wire         pipe_mmcm_lock;
    wire         user_clk;
    wire         dma_clk_125m;
    wire         user_reset;
    wire         user_lnk_up;

    wire [127:0] s_axis_tx_tdata;
    wire [15:0]  s_axis_tx_tkeep;
    wire         s_axis_tx_tlast;
    wire         s_axis_tx_tvalid;
    wire         s_axis_tx_tready;
    wire [3:0]   s_axis_tx_tuser;

    wire [127:0] m_axis_rx_tdata;
    wire [15:0]  m_axis_rx_tkeep;
    wire         m_axis_rx_tlast;
    wire         m_axis_rx_tvalid;
    wire         m_axis_rx_tready;
    wire [21:0]  m_axis_rx_tuser;

    wire [15:0]  cfg_lstatus;
    wire [15:0]  cfg_command;
    wire [15:0]  cfg_dcommand;
    wire [7:0]   cfg_bus_number;
    wire [4:0]   cfg_device_number;
    wire [2:0]   cfg_function_number;
    wire         cfg_to_turnoff;
    wire [4:0]   gt_reset_fsm;
    wire [5:0]   pl_ltssm_state;
    wire [7:0]   dbg_cpll_lock;
    wire [1:0]   dbg_qpll_lock;

    reg cfg_turnoff_ok_r = 1'b0;
    always @(posedge user_clk) begin
        if (user_reset)
            cfg_turnoff_ok_r <= 1'b0;
        else
            cfg_turnoff_ok_r <= cfg_to_turnoff;
    end

    pcie_7x_x8 #(
        .PCIE_GT_DEVICE                ("GTX"),
        .PCIE_USE_MODE                 ("3.0"),
        .ALLOW_X8_GEN2                 ("TRUE"),
        .PCIE_ASYNC_EN                 ("TRUE"), // RXCDR_CFG[63]=1 for SSC + Quad 115 GTGREFCLK
        .C_DATA_WIDTH                  (128),
        .TRN_DW                        ("TRUE"),
        .LINK_CAP_MAX_LINK_SPEED       (4'h2),
        .LINK_CTRL2_TARGET_LINK_SPEED  (4'h2),
        .LINK_CAP_MAX_LINK_WIDTH       (6'h08),
        .LTSSM_MAX_LINK_WIDTH          (6'h08),
        .LINK_STATUS_SLOT_CLOCK_CONFIG ("TRUE"),
        .USER_CLK_FREQ                 (4),       // 500 MHz USERCLK
        .USER_CLK2_DIV2                ("TRUE"),  // 250 MHz USERCLK2
        .PCIE_USERCLK1_FREQ            (5),       // 500 MHz
        .PCIE_USERCLK2_FREQ            (4),       // 250 MHz
        .CFG_VEND_ID                   (16'h10EE),
        .CFG_DEV_ID                    (16'h7028),
        .BAR0                          (32'hFFFFF000),
        .DEV_CAP_MAX_PAYLOAD_SUPPORTED (1),
        .VC0_RX_RAM_LIMIT              (13'h3FF),
        .VC0_TOTAL_CREDITS_CD          (370),
        .VC0_TOTAL_CREDITS_CH          (72),
        .VC0_TOTAL_CREDITS_NPH         (12),
        .VC0_TOTAL_CREDITS_NPD         (24),
        .VC0_TOTAL_CREDITS_PD          (437),
        .VC0_TOTAL_CREDITS_PH          (32),
        .VC0_TX_LASTPACKET             (28)
    ) pcie_7x_x8_i (
        .pci_exp_txn                  (pci_exp_txn),
        .pci_exp_txp                  (pci_exp_txp),
        .pci_exp_rxn                  (pci_exp_rxn),
        .pci_exp_rxp                  (pci_exp_rxp),
        .pipe_mmcm_rst_n              (1'b1),
        .pipe_mmcm_lock               (pipe_mmcm_lock),
        .user_clk_out                 (user_clk),
        .dma_clk_125m_out             (dma_clk_125m),
        .user_reset_out               (user_reset),
        .user_lnk_up                  (user_lnk_up),
        .tx_cfg_gnt                   (1'b1),
        .rx_np_ok                     (1'b1),
        .rx_np_req                    (1'b1),
        .cfg_turnoff_ok               (cfg_turnoff_ok_r),
        .cfg_trn_pending              (1'b0),
        .cfg_pm_halt_aspm_l0s         (1'b0),
        .cfg_pm_halt_aspm_l1          (1'b0),
        .cfg_pm_force_state_en        (1'b0),
        .cfg_pm_force_state           (2'b00),
        .cfg_dsn                      (64'h0000_0001_0100_0A35),
        .cfg_pm_wake                  (1'b0),
        .s_axis_tx_tdata              (s_axis_tx_tdata),
        .s_axis_tx_tvalid             (s_axis_tx_tvalid),
        .s_axis_tx_tready             (s_axis_tx_tready),
        .s_axis_tx_tkeep              (s_axis_tx_tkeep),
        .s_axis_tx_tlast              (s_axis_tx_tlast),
        .s_axis_tx_tuser              (s_axis_tx_tuser),
        .m_axis_rx_tdata              (m_axis_rx_tdata),
        .m_axis_rx_tvalid             (m_axis_rx_tvalid),
        .m_axis_rx_tready             (m_axis_rx_tready),
        .m_axis_rx_tkeep              (m_axis_rx_tkeep),
        .m_axis_rx_tlast              (m_axis_rx_tlast),
        .m_axis_rx_tuser              (m_axis_rx_tuser),
        .tx_err_drop                  (),
        .tx_cfg_req                   (),
        .tx_buf_av                    (),
        .cfg_status                   (),
        .cfg_command                  (cfg_command),
        .cfg_dstatus                  (),
        .cfg_dcommand                 (cfg_dcommand),
        .cfg_lstatus                  (cfg_lstatus),
        .cfg_lcommand                 (),
        .cfg_dcommand2                (),
        .cfg_pcie_link_state          (),
        .cfg_to_turnoff               (cfg_to_turnoff),
        .cfg_bus_number               (cfg_bus_number),
        .cfg_device_number            (cfg_device_number),
        .cfg_function_number          (cfg_function_number),
        .cfg_pmcsr_pme_en             (),
        .cfg_pmcsr_powerstate         (),
        .cfg_pmcsr_pme_status         (),
        .cfg_received_func_lvl_rst    (),
        .cfg_interrupt                (1'b0),
        .cfg_interrupt_rdy            (),
        .cfg_interrupt_assert         (1'b0),
        .cfg_interrupt_di             (8'h00),
        .cfg_interrupt_do             (),
        .cfg_interrupt_mmenable       (),
        .cfg_interrupt_msienable      (),
        .cfg_interrupt_msixenable     (),
        .cfg_interrupt_msixfm         (),
        .cfg_interrupt_stat           (1'b0),
        .cfg_pciecap_interrupt_msgnum (5'd0),
        .sys_clk                      (sys_clk),
        .sys_rst_n                    (sys_rst_n_c),
        .gt_reset_fsm                 (gt_reset_fsm),
        .pl_ltssm_state               (pl_ltssm_state),
        .pipe_pclk_in                 (1'b0),
        .pipe_dclk_in                 (1'b0),
        .pipe_oobclk_in               (1'b0),
        .pipe_userclk1_in             (1'b0),
        .pipe_userclk2_in             (1'b0),
        .pipe_mmcm_lock_in            (1'b0),
        .pipe_rxusrclk_in             (1'b0),
        .pipe_rxoutclk_in             (1'b0),
        .pipe_pclk_sel_out            (),
        .pipe_txoutclk_out            (),
        .pl_sel_lnk_rate              (),
        .pl_sel_lnk_width             (),
        .pl_initial_link_width        (),
        .pl_lane_reversal_mode        (),
        .phy_rdy_n_out                (),
        .dbg_cpll_lock                (dbg_cpll_lock),
        .dbg_qpll_lock                (dbg_qpll_lock),
        .dbg_txresetdone              (),
        .dbg_rxresetdone              (),
        .dbg_rxdetect_found           (),
        .dbg_rxelecidle_low_ever      (),
        .dbg_rxchanisaligned          ()
    );

    // Minimal BAR0 4 KiB CSR block running cleanly on 50 MHz clk50_buf
    wire        csr_req;
    wire        csr_we;
    wire [11:0] csr_addr;
    wire [31:0] csr_wdata;
    reg         csr_ack   = 1'b0;
    reg  [31:0] csr_rdata = 32'h0;
    reg  [31:0] scratch_r = 32'h0;
    reg  [15:0] cfg_lstatus_s1, cfg_lstatus_s2;
    reg  [5:0]  ltssm_s1, ltssm_s2;

    always @(posedge clk50_buf) begin
        cfg_lstatus_s1 <= cfg_lstatus;
        cfg_lstatus_s2 <= cfg_lstatus_s1;
        ltssm_s1       <= pl_ltssm_state;
        ltssm_s2       <= ltssm_s1;
        csr_ack        <= csr_req;
        if (csr_req) begin
            if (csr_we) begin
                if (csr_addr[11:2] == 10'h001)
                    scratch_r <= csr_wdata;
            end else begin
                case (csr_addr[11:2])
                    10'h000: csr_rdata <= 32'h5043_5838; // "PCX8"
                    10'h001: csr_rdata <= scratch_r;
                    10'h002: csr_rdata <= {cfg_lstatus_s2, 2'b00, ltssm_s2, dbg_cpll_lock};
                    10'h003: csr_rdata <= {cfg_command, cfg_dcommand};
                    default: csr_rdata <= 32'h0;
                endcase
            end
        end
    end

    axis128_pcie_to_csr u_csr_bridge (
        .user_clk         (user_clk),
        .user_rst_n       (~user_reset),
        .cfg_completer_id ({cfg_bus_number, cfg_device_number, cfg_function_number}),
        .s_axis_rx_tdata  (m_axis_rx_tdata),
        .s_axis_rx_tkeep  (m_axis_rx_tkeep),
        .s_axis_rx_tlast  (m_axis_rx_tlast),
        .s_axis_rx_tvalid (m_axis_rx_tvalid),
        .s_axis_rx_tuser  (m_axis_rx_tuser),
        .s_axis_rx_tready (m_axis_rx_tready),
        .m_axis_tx_tdata  (s_axis_tx_tdata),
        .m_axis_tx_tkeep  (s_axis_tx_tkeep),
        .m_axis_tx_tlast  (s_axis_tx_tlast),
        .m_axis_tx_tvalid (s_axis_tx_tvalid),
        .m_axis_tx_tuser  (s_axis_tx_tuser),
        .m_axis_tx_tready (s_axis_tx_tready),
        .sys_clk          (clk50_buf),
        .sys_rst_n        (1'b1),
        .csr_req          (csr_req),
        .csr_we           (csr_we),
        .csr_addr         (csr_addr),
        .csr_wdata        (csr_wdata),
        .csr_ack          (csr_ack),
        .csr_rdata        (csr_rdata)
    );

    assign led = ~{user_lnk_up, &dbg_qpll_lock, pipe_mmcm_lock};
endmodule
