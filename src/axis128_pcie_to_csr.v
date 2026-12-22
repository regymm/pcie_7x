// SPDX-License-Identifier: CERN-OHL-P
`default_nettype wire
`timescale 1ns / 1ps

// Option A 128-bit 7-Series PCIe BAR0 Completer:
//   - Minimal 0-LUT-level 250 MHz user_clk AXI-S beat toggle-handshake bridge
//   - Full TLP decoder / SOF@8 straddle / CplD FSM running comfortably in 50 MHz sys_clk
//   - Synchronized warm user_rst_n resets both domains cleanly across PERST# / retrain
module axis128_pcie_to_csr (
    input  wire         user_clk,
    input  wire         user_rst_n,
    input  wire [15:0]  cfg_completer_id,

    input  wire [127:0] s_axis_rx_tdata,
    input  wire [15:0]  s_axis_rx_tkeep,
    input  wire         s_axis_rx_tlast,
    input  wire         s_axis_rx_tvalid,
    input  wire [21:0]  s_axis_rx_tuser,
    output wire         s_axis_rx_tready,

    output wire [127:0] m_axis_tx_tdata,
    output wire [15:0]  m_axis_tx_tkeep,
    output wire         m_axis_tx_tlast,
    output reg          m_axis_tx_tvalid,
    output wire [3:0]   m_axis_tx_tuser,
    input  wire         m_axis_tx_tready,

    input  wire         sys_clk,
    input  wire         sys_rst_n,
    output reg          csr_req,
    output reg          csr_we,
    output reg  [11:0]  csr_addr,
    output reg  [31:0]  csr_wdata,
    input  wire         csr_ack,
    input  wire [31:0]  csr_rdata
);
    assign m_axis_tx_tuser = 4'b0000;

    // -------------------------------------------------------------------------
    // 1. Minimal 250 MHz user_clk Domain (0-LUT-level RX capture + TX valid)
    // -------------------------------------------------------------------------
    reg rx_hold_q     = 1'b0;
    reg rx_req_tog_u  = 1'b0;
    reg rx_ack_prev_u = 1'b0;
    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg rx_ack_s1 = 1'b0;
    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg rx_ack_s2 = 1'b0;

    reg tx_req_prev_u = 1'b0;
    reg tx_ack_tog_u  = 1'b0;
    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg tx_req_s1 = 1'b0;
    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg tx_req_s2 = 1'b0;

    reg rx_ack_tog_sys = 1'b0;
    reg tx_req_tog_sys = 1'b0;

    // Replicated hold FFs keep each 32-bit RX lane capture CE local (0 LUTs)
    wire rx_hold_nxt = (!rx_hold_q) ? s_axis_rx_tvalid : !(rx_ack_s2 != rx_ack_prev_u);
    wire rx_hold_q0, rx_hold_q1, rx_hold_q2, rx_hold_q3, rx_hold_qm;

`ifdef __ICARUS__
    reg [4:0] rx_hold_rep_r = 5'd0;
    always @(posedge user_clk) begin
        if (!user_rst_n) rx_hold_rep_r <= 5'd0;
        else             rx_hold_rep_r <= {5{rx_hold_nxt}};
    end
    assign {rx_hold_qm, rx_hold_q3, rx_hold_q2, rx_hold_q1, rx_hold_q0} = rx_hold_rep_r;
`else
    (* keep = "true", KEEP = "TRUE", dont_touch = "true" *) FDRE #(.INIT(1'b0)) u_rxh0 (.C(user_clk), .CE(1'b1), .R(!user_rst_n), .D(rx_hold_nxt), .Q(rx_hold_q0));
    (* keep = "true", KEEP = "TRUE", dont_touch = "true" *) FDRE #(.INIT(1'b0)) u_rxh1 (.C(user_clk), .CE(1'b1), .R(!user_rst_n), .D(rx_hold_nxt), .Q(rx_hold_q1));
    (* keep = "true", KEEP = "TRUE", dont_touch = "true" *) FDRE #(.INIT(1'b0)) u_rxh2 (.C(user_clk), .CE(1'b1), .R(!user_rst_n), .D(rx_hold_nxt), .Q(rx_hold_q2));
    (* keep = "true", KEEP = "TRUE", dont_touch = "true" *) FDRE #(.INIT(1'b0)) u_rxh3 (.C(user_clk), .CE(1'b1), .R(!user_rst_n), .D(rx_hold_nxt), .Q(rx_hold_q3));
    (* keep = "true", KEEP = "TRUE", dont_touch = "true" *) FDRE #(.INIT(1'b0)) u_rxhm (.C(user_clk), .CE(1'b1), .R(!user_rst_n), .D(rx_hold_nxt), .Q(rx_hold_qm));
`endif

    assign s_axis_rx_tready = !rx_hold_q;

    // Wide RX capture registers: NO synchronous reset, 1-FF CE from local replica
    reg [127:0] rx_tdata_q;
    reg [15:0]  rx_tkeep_q;
    reg [21:0]  rx_tuser_q;
    reg         rx_tlast_q;

    always @(posedge user_clk) begin
        if (!rx_hold_q0) rx_tdata_q[31:0]   <= s_axis_rx_tdata[31:0];
        if (!rx_hold_q1) rx_tdata_q[63:32]  <= s_axis_rx_tdata[63:32];
        if (!rx_hold_q2) rx_tdata_q[95:64]  <= s_axis_rx_tdata[95:64];
        if (!rx_hold_q3) rx_tdata_q[127:96] <= s_axis_rx_tdata[127:96];
        if (!rx_hold_qm) begin
            rx_tkeep_q <= s_axis_rx_tkeep;
            rx_tuser_q <= s_axis_rx_tuser;
            rx_tlast_q <= s_axis_rx_tlast;
        end
    end

    always @(posedge user_clk) begin
        if (!user_rst_n) begin
            rx_hold_q        <= 1'b0;
            rx_req_tog_u     <= 1'b0;
            rx_ack_s1        <= 1'b0;
            rx_ack_s2        <= 1'b0;
            rx_ack_prev_u    <= 1'b0;
            tx_req_s1        <= 1'b0;
            tx_req_s2        <= 1'b0;
            tx_req_prev_u    <= 1'b0;
            tx_ack_tog_u     <= 1'b0;
            m_axis_tx_tvalid <= 1'b0;
        end else begin
            rx_ack_s1 <= rx_ack_tog_sys;
            rx_ack_s2 <= rx_ack_s1;
            tx_req_s1 <= tx_req_tog_sys;
            tx_req_s2 <= tx_req_s1;

            if (!rx_hold_q && s_axis_rx_tvalid) begin
                rx_hold_q    <= 1'b1;
                rx_req_tog_u <= ~rx_req_tog_u;
            end else if (rx_hold_q && (rx_ack_s2 != rx_ack_prev_u)) begin
                rx_hold_q     <= 1'b0;
                rx_ack_prev_u <= rx_ack_s2;
            end

            if (!m_axis_tx_tvalid && (tx_req_s2 != tx_req_prev_u)) begin
                tx_req_prev_u    <= tx_req_s2;
                m_axis_tx_tvalid <= 1'b1;
            end else if (m_axis_tx_tvalid && m_axis_tx_tready) begin
                m_axis_tx_tvalid <= 1'b0;
                tx_ack_tog_u     <= ~tx_ack_tog_u;
            end
        end
    end

    // TX data/keep/last held completely static in sys_clk while handshake active
    reg [127:0] tx_tdata_sys_q;
    reg [15:0]  tx_tkeep_sys_q;
    reg         tx_tlast_sys_q;
    assign m_axis_tx_tdata = tx_tdata_sys_q;
    assign m_axis_tx_tkeep = tx_tkeep_sys_q;
    assign m_axis_tx_tlast = tx_tlast_sys_q;

    // -------------------------------------------------------------------------
    // 2. Full TLP Completer FSM in 50 MHz sys_clk Domain (20.0 ns budget)
    // -------------------------------------------------------------------------
    localparam [6:0]
        FMT_MEM_RD32 = 7'b00_00000,
        FMT_MEM_RD64 = 7'b01_00000,
        FMT_MEM_WR32 = 7'b10_00000,
        FMT_MEM_WR64 = 7'b11_00000,
        FMT_CPLD     = 7'b10_01010;

    function automatic [31:0] bswap32;
        input [31:0] w;
        begin
            bswap32 = {w[7:0], w[15:8], w[23:16], w[31:24]};
        end
    endfunction

    function automatic [11:0] calc_byte_count;
        input [9:0] len_dw;
        input [3:0] fdwbe;
        input [3:0] ldwbe;
        reg [1:0]  lead_z;
        reg [1:0]  trail_z;
        reg [11:0] total_b;
        begin
            total_b = {len_dw, 2'b00};
            if (len_dw == 10'd1) begin
                casez (fdwbe)
                    4'b1??1: calc_byte_count = 12'd4;
                    4'b01?1: calc_byte_count = 12'd3;
                    4'b1?10: calc_byte_count = 12'd3;
                    4'b0011: calc_byte_count = 12'd2;
                    4'b0110: calc_byte_count = 12'd2;
                    4'b1100: calc_byte_count = 12'd2;
                    default: calc_byte_count = 12'd1;
                endcase
            end else if (fdwbe == 4'hF && ldwbe == 4'hF) begin
                calc_byte_count = total_b;
            end else begin
                if      (fdwbe[0]) lead_z = 2'd0;
                else if (fdwbe[1]) lead_z = 2'd1;
                else if (fdwbe[2]) lead_z = 2'd2;
                else if (fdwbe[3]) lead_z = 2'd3;
                else               lead_z = 2'd0;

                if      (ldwbe[3]) trail_z = 2'd0;
                else if (ldwbe[2]) trail_z = 2'd1;
                else if (ldwbe[1]) trail_z = 2'd2;
                else if (ldwbe[0]) trail_z = 2'd3;
                else               trail_z = 2'd0;

                calc_byte_count = total_b - {10'd0, lead_z} - {10'd0, trail_z};
            end
        end
    endfunction

    function automatic [6:0] calc_lower_addr;
        input [6:2] addr_lo;
        input [3:0] fdwbe;
        reg [1:0] off;
        begin
            if      (fdwbe[0] || fdwbe == 4'h0) off = 2'b00;
            else if (fdwbe[1])                  off = 2'b01;
            else if (fdwbe[2])                  off = 2'b10;
            else                                off = 2'b11;
            calc_lower_addr = {addr_lo, off};
        end
    endfunction

    // Synchronize warm user_rst_n into sys_clk so PERST#/retrain resets both domains
    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg urst_n_s1 = 1'b0;
    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg urst_n_s2 = 1'b0;
    always @(posedge sys_clk) begin
        urst_n_s1 <= user_rst_n;
        urst_n_s2 <= urst_n_s1;
    end
    wire fsm_rst_n = sys_rst_n && urst_n_s2;

    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg rx_req_s1 = 1'b0;
    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg rx_req_s2 = 1'b0;
    reg rx_req_prev_sys = 1'b0;
    wire rx_beat_valid = (rx_req_s2 != rx_req_prev_sys);

    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg tx_ack_s1 = 1'b0;
    (* ASYNC_REG = "TRUE", SHIFT_EXTRACT = "NO" *) reg tx_ack_s2 = 1'b0;
    reg tx_ack_prev_sys = 1'b0;

    wire [4:0] is_sof  = rx_tuser_q[14:10];
    wire [4:0] is_eof  = rx_tuser_q[21:17];
    wire       sof_vld = is_sof[4];
    wire       sof_hi  = is_sof[3];
    wire       eof_vld = is_eof[4] || rx_tlast_q;

    localparam [3:0]
        S_IDLE         = 4'd0,
        S_STRADDLE_B1  = 4'd1,
        S_WR_ISSUE     = 4'd2,
        S_WR_WAIT      = 4'd3,
        S_WR_NEXT_BEAT = 4'd4,
        S_RD_ISSUE     = 4'd5,
        S_RD_WAIT      = 4'd6,
        S_TX_WAIT      = 4'd7,
        S_DRAIN        = 4'd8;

    reg [3:0]  state;
    reg        pend_straddle;
    reg [31:0] pend_dw0, pend_dw1;
    reg [11:0] cur_addr;
    reg [9:0]  rem_dw;
    reg        has_more_rx;

    reg [31:0] wr_q0, wr_q1, wr_q2, wr_q3;
    reg [2:0]  wr_cnt, wr_idx;

    reg [2:0]  cpl_tc_q;
    reg [1:0]  cpl_attr_q;
    reg [9:0]  cpl_len_q;
    reg [15:0] cpl_req_id_q;
    reg [7:0]  cpl_tag_q;
    reg [6:0]  cpl_laddr_q;
    reg [11:0] cpl_bcnt_q;
    reg        cpl_hdr_sent_q;
    reg [31:0] rd_q0, rd_q1, rd_q2;
    reg [1:0]  rd_fill_q;

    wire [31:0] dec_dw0 = (state == S_STRADDLE_B1) ? pend_dw0         : rx_tdata_q[31:0];
    wire [31:0] dec_dw1 = (state == S_STRADDLE_B1) ? pend_dw1         : rx_tdata_q[63:32];
    wire [31:0] dec_dw2 = (state == S_STRADDLE_B1) ? rx_tdata_q[31:0] : rx_tdata_q[95:64];
    wire [31:0] dec_dw3 = (state == S_STRADDLE_B1) ? rx_tdata_q[63:32]: rx_tdata_q[127:96];

    wire [6:0]  dec_fmt_type = dec_dw0[30:24];
    wire [2:0]  dec_tc       = dec_dw0[22:20];
    wire        dec_ep       = dec_dw0[14];
    wire [1:0]  dec_attr     = dec_dw0[13:12];
    wire [9:0]  dec_len_dw   = dec_dw0[9:0];
    wire [15:0] dec_req_id   = dec_dw1[31:16];
    wire [7:0]  dec_tag      = dec_dw1[15:8];
    wire [3:0]  dec_ldwbe    = dec_dw1[7:4];
    wire [3:0]  dec_fdwbe    = dec_dw1[3:0];

    wire dec_is_rd32 = (dec_fmt_type == FMT_MEM_RD32) && !dec_ep && (dec_len_dw != 10'd0);
    wire dec_is_rd64 = (dec_fmt_type == FMT_MEM_RD64) && !dec_ep && (dec_len_dw != 10'd0);
    wire dec_is_wr32 = (dec_fmt_type == FMT_MEM_WR32) && !dec_ep && (dec_len_dw != 10'd0);
    wire dec_is_wr64 = (dec_fmt_type == FMT_MEM_WR64) && !dec_ep && (dec_len_dw != 10'd0);
    wire [11:0] dec_addr_3dw = {dec_dw2[11:2], 2'b00};
    wire [11:0] dec_addr_4dw = {dec_dw3[11:2], 2'b00};

    wire [31:0] cur_wr_word = (wr_idx == 3'd0) ? wr_q0 :
                              (wr_idx == 3'd1) ? wr_q1 :
                              (wr_idx == 3'd2) ? wr_q2 : wr_q3;

    always @(posedge sys_clk) begin
        if (!fsm_rst_n) begin
            rx_req_s1       <= 1'b0;
            rx_req_s2       <= 1'b0;
            rx_req_prev_sys <= 1'b0;
            rx_ack_tog_sys  <= 1'b0;
            tx_ack_s1       <= 1'b0;
            tx_ack_s2       <= 1'b0;
            tx_ack_prev_sys <= 1'b0;
            tx_req_tog_sys  <= 1'b0;
            tx_tdata_sys_q  <= 128'd0;
            tx_tkeep_sys_q  <= 16'd0;
            tx_tlast_sys_q  <= 1'b0;
            csr_req         <= 1'b0;
            csr_we          <= 1'b0;
            csr_addr        <= 12'd0;
            csr_wdata       <= 32'd0;
            state           <= S_IDLE;
            pend_straddle   <= 1'b0;
            pend_dw0        <= 32'd0;
            pend_dw1        <= 32'd0;
            cur_addr        <= 12'd0;
            rem_dw          <= 10'd0;
            has_more_rx     <= 1'b0;
            wr_q0           <= 32'd0;
            wr_q1           <= 32'd0;
            wr_q2           <= 32'd0;
            wr_q3           <= 32'd0;
            wr_cnt          <= 3'd0;
            wr_idx          <= 3'd0;
            cpl_tc_q        <= 3'd0;
            cpl_attr_q      <= 2'd0;
            cpl_len_q       <= 10'd0;
            cpl_req_id_q    <= 16'd0;
            cpl_tag_q       <= 8'd0;
            cpl_laddr_q     <= 7'd0;
            cpl_bcnt_q      <= 12'd0;
            cpl_hdr_sent_q  <= 1'b0;
            rd_q0           <= 32'd0;
            rd_q1           <= 32'd0;
            rd_q2           <= 32'd0;
            rd_fill_q       <= 2'd0;
        end else begin
            rx_req_s1 <= rx_req_tog_u;
            rx_req_s2 <= rx_req_s1;
            tx_ack_s1 <= tx_ack_tog_u;
            tx_ack_s2 <= tx_ack_s1;

            case (state)
                S_IDLE: begin
                    if (rx_beat_valid) begin
                        rx_req_prev_sys <= rx_req_s2;
                        rx_ack_tog_sys  <= ~rx_ack_tog_sys;
                        if (sof_vld) begin
                            if (sof_hi) begin
                                pend_straddle <= 1'b1;
                                pend_dw0      <= rx_tdata_q[95:64];
                                pend_dw1      <= rx_tdata_q[127:96];
                                state         <= S_STRADDLE_B1;
                            end else if (dec_is_rd32 || dec_is_rd64) begin
                                cur_addr       <= dec_is_rd64 ? dec_addr_4dw : dec_addr_3dw;
                                rem_dw         <= dec_len_dw;
                                cpl_tc_q       <= dec_tc;
                                cpl_attr_q     <= dec_attr;
                                cpl_len_q      <= dec_len_dw;
                                cpl_req_id_q   <= dec_req_id;
                                cpl_tag_q      <= dec_tag;
                                cpl_laddr_q    <= calc_lower_addr(dec_is_rd64 ? dec_addr_4dw[6:2] : dec_addr_3dw[6:2], dec_fdwbe);
                                cpl_bcnt_q     <= calc_byte_count(dec_len_dw, dec_fdwbe, dec_ldwbe);
                                cpl_hdr_sent_q <= 1'b0;
                                rd_fill_q      <= 2'd0;
                                if (eof_vld) begin
                                    state <= S_RD_ISSUE;
                                end else begin
                                    has_more_rx <= 1'b1;
                                    state       <= S_DRAIN;
                                end
                            end else if (dec_is_wr32) begin
                                cur_addr    <= dec_addr_3dw;
                                wr_q0       <= bswap32(dec_dw3);
                                wr_cnt      <= 3'd1;
                                wr_idx      <= 3'd0;
                                rem_dw      <= dec_len_dw - 10'd1;
                                has_more_rx <= !eof_vld;
                                state       <= S_WR_ISSUE;
                            end else if (dec_is_wr64) begin
                                cur_addr    <= dec_addr_4dw;
                                rem_dw      <= dec_len_dw;
                                has_more_rx <= !eof_vld;
                                state       <= eof_vld ? S_IDLE : S_WR_NEXT_BEAT;
                            end else begin
                                state <= eof_vld ? S_IDLE : S_DRAIN;
                            end
                        end
                    end
                end

                S_STRADDLE_B1: begin
                    if (rx_beat_valid) begin
                        rx_req_prev_sys <= rx_req_s2;
                        rx_ack_tog_sys  <= ~rx_ack_tog_sys;
                        if (sof_vld && sof_hi) begin
                            pend_straddle <= 1'b1;
                            pend_dw0      <= rx_tdata_q[95:64];
                            pend_dw1      <= rx_tdata_q[127:96];
                        end else begin
                            pend_straddle <= 1'b0;
                        end

                        if (dec_is_rd32 || dec_is_rd64) begin
                            cur_addr       <= dec_is_rd64 ? dec_addr_4dw : dec_addr_3dw;
                            rem_dw         <= dec_len_dw;
                            cpl_tc_q       <= dec_tc;
                            cpl_attr_q     <= dec_attr;
                            cpl_len_q      <= dec_len_dw;
                            cpl_req_id_q   <= dec_req_id;
                            cpl_tag_q      <= dec_tag;
                            cpl_laddr_q    <= calc_lower_addr(dec_is_rd64 ? dec_addr_4dw[6:2] : dec_addr_3dw[6:2], dec_fdwbe);
                            cpl_bcnt_q     <= calc_byte_count(dec_len_dw, dec_fdwbe, dec_ldwbe);
                            cpl_hdr_sent_q <= 1'b0;
                            rd_fill_q      <= 2'd0;
                            state          <= S_RD_ISSUE;
                        end else if (dec_is_wr32) begin
                            cur_addr <= dec_addr_3dw;
                            wr_q0    <= bswap32(rx_tdata_q[63:32]);
                            wr_q1    <= bswap32(rx_tdata_q[95:64]);
                            wr_q2    <= bswap32(rx_tdata_q[127:96]);
                            wr_idx   <= 3'd0;
                            if (sof_vld && sof_hi) begin
                                wr_cnt      <= 3'd1;
                                rem_dw      <= dec_len_dw - 10'd1;
                                has_more_rx <= 1'b0;
                            end else if (dec_len_dw == 10'd1) begin
                                wr_cnt      <= 3'd1;
                                rem_dw      <= 10'd0;
                                has_more_rx <= 1'b0;
                            end else if (dec_len_dw == 10'd2) begin
                                wr_cnt      <= 3'd2;
                                rem_dw      <= 10'd0;
                                has_more_rx <= 1'b0;
                            end else if (dec_len_dw == 10'd3) begin
                                wr_cnt      <= 3'd3;
                                rem_dw      <= 10'd0;
                                has_more_rx <= 1'b0;
                            end else begin
                                wr_cnt      <= 3'd3;
                                rem_dw      <= dec_len_dw - 10'd3;
                                has_more_rx <= !eof_vld;
                            end
                            state <= S_WR_ISSUE;
                        end else if (dec_is_wr64) begin
                            cur_addr <= dec_addr_4dw;
                            wr_q0    <= bswap32(rx_tdata_q[95:64]);
                            wr_q1    <= bswap32(rx_tdata_q[127:96]);
                            wr_idx   <= 3'd0;
                            if (sof_vld && sof_hi) begin
                                rem_dw      <= dec_len_dw;
                                has_more_rx <= 1'b0;
                                state       <= S_STRADDLE_B1;
                            end else if (dec_len_dw == 10'd1) begin
                                wr_cnt      <= 3'd1;
                                rem_dw      <= 10'd0;
                                has_more_rx <= 1'b0;
                                state       <= S_WR_ISSUE;
                            end else if (dec_len_dw == 10'd2) begin
                                wr_cnt      <= 3'd2;
                                rem_dw      <= 10'd0;
                                has_more_rx <= 1'b0;
                                state       <= S_WR_ISSUE;
                            end else begin
                                wr_cnt      <= 3'd2;
                                rem_dw      <= dec_len_dw - 10'd2;
                                has_more_rx <= !eof_vld;
                                state       <= S_WR_ISSUE;
                            end
                        end else begin
                            if (!eof_vld && !(sof_vld && sof_hi))
                                state <= S_DRAIN;
                            else if (sof_vld && sof_hi)
                                state <= S_STRADDLE_B1;
                            else
                                state <= S_IDLE;
                        end
                    end
                end

                S_WR_NEXT_BEAT: begin
                    if (rx_beat_valid) begin
                        rx_req_prev_sys <= rx_req_s2;
                        rx_ack_tog_sys  <= ~rx_ack_tog_sys;
                        if (sof_vld && sof_hi) begin
                            pend_straddle <= 1'b1;
                            pend_dw0      <= rx_tdata_q[95:64];
                            pend_dw1      <= rx_tdata_q[127:96];
                        end
                        wr_q0  <= bswap32(rx_tdata_q[31:0]);
                        wr_q1  <= bswap32(rx_tdata_q[63:32]);
                        wr_q2  <= bswap32(rx_tdata_q[95:64]);
                        wr_q3  <= bswap32(rx_tdata_q[127:96]);
                        wr_idx <= 3'd0;
                        if (rem_dw == 10'd0) begin
                            if (eof_vld)
                                state <= ((sof_vld && sof_hi) || pend_straddle) ? S_STRADDLE_B1 : S_IDLE;
                        end else if (rem_dw == 10'd1) begin
                            wr_cnt      <= 3'd1;
                            rem_dw      <= 10'd0;
                            has_more_rx <= !eof_vld;
                            state       <= S_WR_ISSUE;
                        end else if (rem_dw == 10'd2) begin
                            wr_cnt      <= 3'd2;
                            rem_dw      <= 10'd0;
                            has_more_rx <= !eof_vld;
                            state       <= S_WR_ISSUE;
                        end else if (rem_dw == 10'd3) begin
                            wr_cnt      <= 3'd3;
                            rem_dw      <= 10'd0;
                            has_more_rx <= !eof_vld;
                            state       <= S_WR_ISSUE;
                        end else begin
                            wr_cnt      <= 3'd4;
                            rem_dw      <= rem_dw - 10'd4;
                            has_more_rx <= !eof_vld;
                            state       <= S_WR_ISSUE;
                        end
                    end
                end

                S_WR_ISSUE: begin
                    csr_req   <= 1'b1;
                    csr_we    <= 1'b1;
                    csr_addr  <= cur_addr;
                    csr_wdata <= cur_wr_word;
                    state     <= S_WR_WAIT;
                end

                S_WR_WAIT: begin
                    if (csr_ack) begin
                        csr_req  <= 1'b0;
                        cur_addr <= cur_addr + 12'd4;
                        if ((wr_idx + 3'd1) < wr_cnt) begin
                            wr_idx <= wr_idx + 3'd1;
                            state  <= S_WR_ISSUE;
                        end else if (has_more_rx) begin
                            state <= S_WR_NEXT_BEAT;
                        end else if (pend_straddle) begin
                            state <= S_STRADDLE_B1;
                        end else begin
                            state <= S_IDLE;
                        end
                    end
                end

                S_RD_ISSUE: begin
                    csr_req  <= 1'b1;
                    csr_we   <= 1'b0;
                    csr_addr <= cur_addr;
                    state    <= S_RD_WAIT;
                end

                S_RD_WAIT: begin
                    if (csr_ack) begin
                        csr_req  <= 1'b0;
                        cur_addr <= cur_addr + 12'd4;
                        rem_dw   <= rem_dw - 10'd1;
                        if (!cpl_hdr_sent_q) begin
                            cpl_hdr_sent_q <= 1'b1;
                            tx_tdata_sys_q <= {
                                bswap32(csr_rdata),
                                cpl_req_id_q, cpl_tag_q, 1'b0, cpl_laddr_q,
                                cfg_completer_id, 3'b000, 1'b0, cpl_bcnt_q,
                                1'b0, FMT_CPLD, 1'b0, cpl_tc_q, 4'b0000, 1'b0, 1'b0, cpl_attr_q, 2'b00, cpl_len_q
                            };
                            tx_tkeep_sys_q <= 16'hFFFF;
                            tx_tlast_sys_q <= (rem_dw == 10'd1);
                            tx_req_tog_sys <= ~tx_req_tog_sys;
                            state          <= S_TX_WAIT;
                        end else if (rem_dw == 10'd1) begin
                            case (rd_fill_q)
                                2'd0: begin
                                    tx_tdata_sys_q <= {96'd0, bswap32(csr_rdata)};
                                    tx_tkeep_sys_q <= 16'h000F;
                                end
                                2'd1: begin
                                    tx_tdata_sys_q <= {64'd0, bswap32(csr_rdata), rd_q0};
                                    tx_tkeep_sys_q <= 16'h00FF;
                                end
                                2'd2: begin
                                    tx_tdata_sys_q <= {32'd0, bswap32(csr_rdata), rd_q1, rd_q0};
                                    tx_tkeep_sys_q <= 16'h0FFF;
                                end
                                default: begin
                                    tx_tdata_sys_q <= {bswap32(csr_rdata), rd_q2, rd_q1, rd_q0};
                                    tx_tkeep_sys_q <= 16'hFFFF;
                                end
                            endcase
                            tx_tlast_sys_q <= 1'b1;
                            tx_req_tog_sys <= ~tx_req_tog_sys;
                            rd_fill_q      <= 2'd0;
                            state          <= S_TX_WAIT;
                        end else if (rd_fill_q == 2'd3) begin
                            tx_tdata_sys_q <= {bswap32(csr_rdata), rd_q2, rd_q1, rd_q0};
                            tx_tkeep_sys_q <= 16'hFFFF;
                            tx_tlast_sys_q <= 1'b0;
                            tx_req_tog_sys <= ~tx_req_tog_sys;
                            rd_fill_q      <= 2'd0;
                            state          <= S_TX_WAIT;
                        end else begin
                            case (rd_fill_q)
                                2'd0:    rd_q0 <= bswap32(csr_rdata);
                                2'd1:    rd_q1 <= bswap32(csr_rdata);
                                default: rd_q2 <= bswap32(csr_rdata);
                            endcase
                            rd_fill_q <= rd_fill_q + 2'd1;
                            state     <= S_RD_ISSUE;
                        end
                    end
                end

                S_TX_WAIT: begin
                    if (tx_ack_s2 != tx_ack_prev_sys) begin
                        tx_ack_prev_sys <= tx_ack_s2;
                        if (rem_dw != 10'd0)
                            state <= S_RD_ISSUE;
                        else if (pend_straddle)
                            state <= S_STRADDLE_B1;
                        else
                            state <= S_IDLE;
                    end
                end

                S_DRAIN: begin
                    if (rx_beat_valid) begin
                        rx_req_prev_sys <= rx_req_s2;
                        rx_ack_tog_sys  <= ~rx_ack_tog_sys;
                        if (eof_vld) begin
                            if (sof_vld && sof_hi) begin
                                pend_straddle <= 1'b1;
                                pend_dw0      <= rx_tdata_q[95:64];
                                pend_dw1      <= rx_tdata_q[127:96];
                                state         <= S_STRADDLE_B1;
                            end else if (pend_straddle) begin
                                state <= S_STRADDLE_B1;
                            end else begin
                                state <= S_IDLE;
                            end
                        end
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
