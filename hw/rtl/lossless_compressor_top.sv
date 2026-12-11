`timescale 1ns / 1ps

module lossless_compressor_top #(
    parameter int DATA_WIDTH   = 16,
    parameter int PIXEL_WIDTH  = 14,
    parameter int K            = 3,    // Параметр Райса
    parameter int Q_LIMIT      = 16,
    parameter int OUT_WIDTH    = 32,
    parameter int FRAME_HEIGHT = 1080
)(
    input  logic                  axi_clk,
    input  logic                  aresetn,

    // Slave AXI4-Stream (от MIPI CSI-2 RX Subsystem)
    input  logic                  s_axis_tvalid,
    input  logic [DATA_WIDTH-1:0] s_axis_tdata,
    input  logic                  s_axis_tlast,
    input  logic [0:0]            s_axis_tuser,
    output logic                  s_axis_tready,

    // Master AXI4-Stream (сжатый 32-битный поток)
    input  logic                  m_axis_tready,
    output logic                  m_axis_tvalid,
    output logic [OUT_WIDTH-1:0]  m_axis_tdata,
    output logic                  m_axis_tlast,
    output logic [0:0]            m_axis_tuser,

    // Метаданные размера кадра
    output logic [31:0]           frame_word_cnt,
    output logic                  frame_done
);

    localparam int LEN_WIDTH = $clog2(OUT_WIDTH + 1);

    // DPCM -> Golomb-Rice
    logic                  dpcm_tvalid;
    logic                  dpcm_tready;
    logic [DATA_WIDTH-1:0] dpcm_tdata;
    logic                  dpcm_tlast;
    logic [0:0]            dpcm_tuser;
    logic                  dpcm_is_ref;

    // Golomb-Rice -> Bit Packer
    logic                  gr_tvalid;
    logic                  gr_tready;
    logic [OUT_WIDTH-1:0]  gr_tdata;
    logic [LEN_WIDTH-1:0]  gr_code_len;
    logic                  gr_tlast;
    logic [0:0]            gr_tuser;

    dpcm_1d #(
        .DATA_WIDTH    (DATA_WIDTH),
        .PIXEL_WIDTH   (PIXEL_WIDTH)
    ) u_dpcm_1d (
        .axi_clk       (axi_clk),
        .aresetn       (aresetn),
        .s_axis_tvalid (s_axis_tvalid),
        .s_axis_tdata  (s_axis_tdata),
        .s_axis_tlast  (s_axis_tlast),
        .s_axis_tuser  (s_axis_tuser),
        .s_axis_tready (s_axis_tready),
        .m_axis_tready (dpcm_tready),
        .m_axis_tvalid (dpcm_tvalid),
        .m_axis_tdata  (dpcm_tdata),
        .m_axis_tlast  (dpcm_tlast),
        .m_axis_tuser  (dpcm_tuser),
        .m_axis_is_ref (dpcm_is_ref)
    );

    golomb_rice_encoder #(
        .DATA_WIDTH      (DATA_WIDTH),
        .PIXEL_WIDTH     (PIXEL_WIDTH),
        .K               (K),
        .Q_LIMIT         (Q_LIMIT),
        .CODE_WIDTH      (OUT_WIDTH),
        .LEN_WIDTH       (LEN_WIDTH)
    ) u_golomb_rice (
        .axi_clk         (axi_clk),
        .aresetn         (aresetn),
        .s_axis_tvalid   (dpcm_tvalid),
        .s_axis_tdata    (dpcm_tdata),
        .s_axis_tlast    (dpcm_tlast),
        .s_axis_tuser    (dpcm_tuser),
        .s_axis_is_ref   (dpcm_is_ref),
        .s_axis_tready   (dpcm_tready),
        .m_axis_tready   (gr_tready),
        .m_axis_tvalid   (gr_tvalid),
        .m_axis_tdata    (gr_tdata),
        .m_axis_code_len (gr_code_len),
        .m_axis_tlast    (gr_tlast),
        .m_axis_tuser    (gr_tuser)
    );

    bit_packer #(
        .CODE_WIDTH     (OUT_WIDTH),
        .OUT_WIDTH      (OUT_WIDTH),
        .LEN_WIDTH      (LEN_WIDTH),
        .FRAME_HEIGHT   (FRAME_HEIGHT)
    ) u_bit_packer (
        .axi_clk        (axi_clk),
        .aresetn        (aresetn),
        .s_axis_tvalid  (gr_tvalid),
        .s_axis_tdata   (gr_tdata),
        .s_axis_code_len(gr_code_len),
        .s_axis_tlast   (gr_tlast),
        .s_axis_tuser   (gr_tuser),
        .s_axis_tready  (gr_tready),
        .m_axis_tready  (m_axis_tready),
        .m_axis_tvalid  (m_axis_tvalid),
        .m_axis_tdata   (m_axis_tdata),
        .m_axis_tlast   (m_axis_tlast),
        .m_axis_tuser   (m_axis_tuser),
        .frame_word_cnt (frame_word_cnt),
        .frame_done     (frame_done)
    );

endmodule