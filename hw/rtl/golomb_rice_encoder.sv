`timescale 1ns / 1ps

module golomb_rice_encoder #(
    parameter int DATA_WIDTH  = 16,
    parameter int PIXEL_WIDTH = 14,
    parameter int K           = 3,   // Параметр Райса (2 или 3)
    parameter int Q_LIMIT     = 16,  // Порог перехода в Escape-режим (усечение)
    parameter int CODE_WIDTH  = 32,
    parameter int LEN_WIDTH   = $clog2(CODE_WIDTH + 1)
)(
    input  logic                    axi_clk,
    input  logic                    aresetn,

    // Slave AXI4-Stream (от dpcm_1d)
    input  logic                    s_axis_tvalid,
    input  logic [DATA_WIDTH-1:0]   s_axis_tdata,
    input  logic                    s_axis_tlast,
    input  logic [0:0]              s_axis_tuser,
    input  logic                    s_axis_is_ref,
    output logic                    s_axis_tready,

    // Master AXI4-Stream (в bit_packer)
    input  logic                    m_axis_tready,
    output logic                    m_axis_tvalid,
    output logic [CODE_WIDTH-1:0]   m_axis_tdata,     // Кодовое слово (выровнено по младшему биту)
    output logic [LEN_WIDTH-1:0]    m_axis_code_len,  // Число валидных бит в m_axis_tdata (1..31)
    output logic                    m_axis_tlast,
    output logic [0:0]              m_axis_tuser
);

    // Для 14-битных пикселей дельта лежит в [-16383, +16383] => ZigZag N в [0, 32766] (15 бит)
    localparam int N_RAW_WIDTH = PIXEL_WIDTH + 1;
    localparam int ESC_BITS    = Q_LIMIT + N_RAW_WIDTH;
    localparam int Q_TRUNC_W   = $clog2(Q_LIMIT);

    // synthesis translate_off
    initial begin
        if (ESC_BITS > CODE_WIDTH) begin
            $error("CODE_WIDTH (%0d) must be >= Q_LIMIT + PIXEL_WIDTH + 1 (%0d)", CODE_WIDTH, ESC_BITS);
        end
        if (Q_LIMIT + K > CODE_WIDTH) begin
            $error("CODE_WIDTH (%0d) must be >= Q_LIMIT + K (%0d)", CODE_WIDTH, Q_LIMIT + K);
        end
    end
    // synthesis translate_on

    logic [DATA_WIDTH-1:0]  zigzag_n;
    logic [DATA_WIDTH-1:0]  quotient_q;
    logic [K-1:0]           remainder_r;
    logic                   is_escape;
    logic [Q_TRUNC_W-1:0]   q_trunc;
    logic [CODE_WIDTH-1:0]  unary_code;

    logic [CODE_WIDTH-1:0]  next_code;
    logic [LEN_WIDTH-1:0]   next_len;

    // Комбинаторная математика Голомба-Райса
    // Беззнаковое ZigZag-отображение (репликация знакового бита вместо >>>)
    assign zigzag_n    = (s_axis_tdata << 1) ^ {DATA_WIDTH{s_axis_tdata[DATA_WIDTH-1]}};

    // Разделение на частное Q и остаток R
    assign quotient_q  = zigzag_n >> K;
    assign remainder_r = zigzag_n[K-1:0];

    // Проверка порога усечения и генерация унарного префикса (Q единиц + замыкающий 0)
    assign is_escape   = (quotient_q >= DATA_WIDTH'(Q_LIMIT));
    assign q_trunc     = quotient_q[Q_TRUNC_W-1:0];
    assign unary_code  = ((CODE_WIDTH'(1) << q_trunc) - CODE_WIDTH'(1)) << 1;

    // Формирование итогового слова и его длины (старшие неиспользуемые биты = 0)
    always_comb begin
        next_code = '0;
        next_len  = '0;

        if (s_axis_is_ref) begin
            // Опорный пиксель: 14 сырых бит напрямую
            next_code[PIXEL_WIDTH-1:0] = s_axis_tdata[PIXEL_WIDTH-1:0];
            next_len                   = LEN_WIDTH'(PIXEL_WIDTH);
        end else if (is_escape) begin
            // Escape-код: Q_LIMIT единиц (без замыкающего 0) + 15 бит N
            next_code[ESC_BITS-1:0] = {{Q_LIMIT{1'b1}}, zigzag_n[N_RAW_WIDTH-1:0]};
            next_len                = LEN_WIDTH'(ESC_BITS);
        end else begin
            // Штатный код Голомба-Райса: [Q единиц + 0] + [K бит R]
            next_code = (unary_code << K) | {{(CODE_WIDTH - K){1'b0}}, remainder_r};
            next_len  = LEN_WIDTH'(q_trunc) + LEN_WIDTH'(K + 1);
        end
    end

    // Выходной конвейерный регистр и AXI4-Stream Handshake
    assign s_axis_tready = !m_axis_tvalid || m_axis_tready; // 

    always_ff @(posedge axi_clk or negedge aresetn) begin
        if (!aresetn) begin
            m_axis_tvalid   <= 1'b0;
            m_axis_tdata    <= '0;
            m_axis_code_len <= '0;
            m_axis_tlast    <= 1'b0;
            m_axis_tuser    <= 1'b0;
        end else if (s_axis_tready) begin
            m_axis_tvalid <= s_axis_tvalid;

            if (s_axis_tvalid) begin
                m_axis_tdata    <= next_code;
                m_axis_code_len <= next_len;
                m_axis_tlast    <= s_axis_tlast;
                m_axis_tuser    <= s_axis_tuser;
            end
        end
    end

endmodule