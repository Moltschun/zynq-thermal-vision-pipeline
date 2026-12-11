`timescale 1ns / 1ps

module bit_packer #(
    parameter int CODE_WIDTH   = 32,
    parameter int OUT_WIDTH    = 32,
    parameter int LEN_WIDTH    = $clog2(CODE_WIDTH + 1),
    parameter int FRAME_HEIGHT = 1080
)(
    input  logic                    axi_clk,
    input  logic                    aresetn,

    // Slave AXI4-Stream (от golomb_rice_encoder)
    input  logic                    s_axis_tvalid,
    input  logic [CODE_WIDTH-1:0]   s_axis_tdata,     // Код выровнен по LSB, старшие биты = 0
    input  logic [LEN_WIDTH-1:0]    s_axis_code_len,  // Число валидных бит (1..31)
    input  logic                    s_axis_tlast,     // End of Line (EOL)
    input  logic [0:0]              s_axis_tuser,     // Start of Frame (SOF)
    output logic                    s_axis_tready,

    // Master AXI4-Stream (выровненные 32-битные слова сжатого потока)
    input  logic                    m_axis_tready,
    output logic                    m_axis_tvalid,
    output logic [OUT_WIDTH-1:0]    m_axis_tdata,     // MSB-first упакованное слово
    output logic                    m_axis_tlast,     // End of Frame (EOF) сжатого кадра
    output logic [0:0]              m_axis_tuser,     // Start of Frame (SOF) на 1-м слове кадра

    // Метаданные сжатого кадра
    output logic [31:0]             frame_word_cnt,   // Итоговое число 32-бит слов в кадре
    output logic                    frame_done        // Импульс (1 такт) по завершении кадра
);

    localparam int BUF_WIDTH  = 2 * OUT_WIDTH;
    localparam int CNT_WIDTH  = $clog2(BUF_WIDTH + 1);
    localparam int LINE_WIDTH = (FRAME_HEIGHT > 1) ? $clog2(FRAME_HEIGHT) : 1;

    // synthesis translate_off
    initial begin
        if (CODE_WIDTH > OUT_WIDTH) begin
            $error("CODE_WIDTH (%0d) must be <= OUT_WIDTH (%0d)", CODE_WIDTH, OUT_WIDTH);
        end
    end
    // synthesis translate_on

    logic [BUF_WIDTH-1:0]   bit_buf;
    logic [CNT_WIDTH-1:0]   bit_cnt;
    logic [LINE_WIDTH-1:0]  line_cnt;
    logic                   flush_pending;
    logic                   frame_sof_pending;
    logic [31:0]            word_cnt_running;

    logic                   out_ready;
    logic [BUF_WIDTH-1:0]   cur_buf;
    logic [CNT_WIDTH-1:0]   cur_cnt;
    logic [LINE_WIDTH-1:0]  cur_line;
    logic                   cur_sof;
    logic                   is_eof;
    logic [31:0]            base_word_cnt;

    logic [CNT_WIDTH-1:0]   shift_amt;
    logic [BUF_WIDTH-1:0]   merged_buf;
    logic [CNT_WIDTH-1:0]   merged_cnt;

    // Выходной регистр готов принять новое слово
    assign out_ready     = !m_axis_tvalid || m_axis_tready;
    // Принимаем новый код только если выход свободен и не идёт досыл хвоста кадра
    assign s_axis_tready = !flush_pending && out_ready;

    // Комбинаторная укладка нового кода в 64-битный аккумулятор
    always_comb begin
        // Начало нового кадра (SOF) очищает возможный мусор прерванного кадра
        if (s_axis_tuser[0]) begin
            cur_buf       = '0;
            cur_cnt       = '0;
            cur_line      = '0;
            cur_sof       = 1'b1;
            base_word_cnt = 32'd0;
        end else begin
            cur_buf       = bit_buf;
            cur_cnt       = bit_cnt;
            cur_line      = line_cnt;
            cur_sof       = frame_sof_pending;
            base_word_cnt = word_cnt_running;
        end

        is_eof     = s_axis_tlast && (cur_line == LINE_WIDTH'(FRAME_HEIGHT - 1));
        shift_amt  = CNT_WIDTH'(BUF_WIDTH) - cur_cnt - CNT_WIDTH'(s_axis_code_len);
        merged_buf = cur_buf | (BUF_WIDTH'(s_axis_tdata) << shift_amt);
        merged_cnt = cur_cnt + CNT_WIDTH'(s_axis_code_len);
    end

    // Конечный автомат упаковки и выдачи 32-битных слов
    always_ff @(posedge axi_clk or negedge aresetn) begin
        if (!aresetn) begin
            bit_buf           <= '0;
            bit_cnt           <= '0;
            line_cnt          <= '0;
            flush_pending     <= 1'b0;
            frame_sof_pending <= 1'b0;
            word_cnt_running  <= '0;

            m_axis_tvalid     <= 1'b0;
            m_axis_tdata      <= '0;
            m_axis_tlast      <= 1'b0;
            m_axis_tuser      <= 1'b0;
            frame_word_cnt    <= '0;
            frame_done        <= 1'b0;
        end else begin
            frame_done <= 1'b0;

            if (out_ready) begin
                if (flush_pending) begin
                    // Выталкиваем оставшийся хвост кадра (уже дополнен нулями справа)
                    m_axis_tvalid     <= 1'b1;
                    m_axis_tdata      <= bit_buf[BUF_WIDTH-1 -: OUT_WIDTH];
                    m_axis_tlast      <= 1'b1;
                    m_axis_tuser      <= frame_sof_pending;

                    frame_word_cnt    <= word_cnt_running + 32'd1;
                    frame_done        <= 1'b1;
                    word_cnt_running  <= 32'd0;

                    bit_buf           <= '0;
                    bit_cnt           <= '0;
                    flush_pending     <= 1'b0;
                    frame_sof_pending <= 1'b0;

                end else if (s_axis_tvalid) begin
                    // Обновляем счётчик строк
                    if (s_axis_tlast) begin
                        line_cnt <= is_eof ? '0 : (cur_line + LINE_WIDTH'(1));
                    end else begin
                        line_cnt <= cur_line;
                    end

                    if (is_eof) begin
                        if (merged_cnt <= CNT_WIDTH'(OUT_WIDTH)) begin
                            // Конец кадра и все биты поместились в одно слово
                            m_axis_tvalid     <= 1'b1;
                            m_axis_tdata      <= merged_buf[BUF_WIDTH-1 -: OUT_WIDTH];
                            m_axis_tlast      <= 1'b1;
                            m_axis_tuser      <= cur_sof;

                            frame_word_cnt    <= base_word_cnt + 32'd1;
                            frame_done        <= 1'b1;
                            word_cnt_running  <= 32'd0;

                            bit_buf           <= '0;
                            bit_cnt           <= '0;
                            frame_sof_pending <= 1'b0;
                        end else begin
                            // Конец кадра, но осталось > 32 бит: шлём слово сейчас + Flush на следующем такте
                            m_axis_tvalid     <= 1'b1;
                            m_axis_tdata      <= merged_buf[BUF_WIDTH-1 -: OUT_WIDTH];
                            m_axis_tlast      <= 1'b0;
                            m_axis_tuser      <= cur_sof;

                            word_cnt_running  <= base_word_cnt + 32'd1;
                            bit_buf           <= merged_buf << OUT_WIDTH;
                            bit_cnt           <= merged_cnt - CNT_WIDTH'(OUT_WIDTH);
                            flush_pending     <= 1'b1;
                            frame_sof_pending <= 1'b0;
                        end
                    end else if (merged_cnt >= CNT_WIDTH'(OUT_WIDTH)) begin
                        // Штатная выдача готового 32-битного слова
                        m_axis_tvalid     <= 1'b1;
                        m_axis_tdata      <= merged_buf[BUF_WIDTH-1 -: OUT_WIDTH];
                        m_axis_tlast      <= 1'b0;
                        m_axis_tuser      <= cur_sof;

                        word_cnt_running  <= base_word_cnt + 32'd1;
                        bit_buf           <= merged_buf << OUT_WIDTH;
                        bit_cnt           <= merged_cnt - CNT_WIDTH'(OUT_WIDTH);
                        frame_sof_pending <= 1'b0;
                    end else begin
                        // Копим биты дальше, выходного слова на этом такте нет
                        m_axis_tvalid     <= 1'b0;
                        m_axis_tlast      <= 1'b0;
                        m_axis_tuser      <= 1'b0;

                        word_cnt_running  <= base_word_cnt;
                        bit_buf           <= merged_buf;
                        bit_cnt           <= merged_cnt;
                        frame_sof_pending <= cur_sof;
                    end
                end else begin
                    // Вход простаивает, предыдущее выходное слово уже забрали
                    m_axis_tvalid <= 1'b0;
                    m_axis_tlast  <= 1'b0;
                    m_axis_tuser  <= 1'b0;
                end
            end
        end
    end

endmodule