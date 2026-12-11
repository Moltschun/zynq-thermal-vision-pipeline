`timescale 1ns / 1ps

module tb_lossless_compressor;

    localparam int WIDTH        = 1920;
    localparam int HEIGHT       = 1080;
    localparam int TOTAL_PIXELS = WIDTH * HEIGHT;
    localparam int DATA_WIDTH   = 16;
    localparam int PIXEL_WIDTH  = 14;
    localparam int K            = 3;
    localparam int Q_LIMIT      = 16;
    localparam int OUT_WIDTH    = 32;

    // 1 = включить периодические паузы tready / tvalid для стресс-теста AXI
    localparam bit ENABLE_STRESS = 1'b1;

    // Тактовая частота ~148.5 МГц (период 6.734 нс)
    localparam realtime CLK_HALF_PERIOD = 3.367;

    logic                  axi_clk;
    logic                  aresetn;

    logic                  s_axis_tvalid;
    logic [DATA_WIDTH-1:0] s_axis_tdata;
    logic                  s_axis_tlast;
    logic [0:0]            s_axis_tuser;
    logic                  s_axis_tready;

    logic                  m_axis_tready;
    logic                  m_axis_tvalid;
    logic [OUT_WIDTH-1:0]  m_axis_tdata;
    logic                  m_axis_tlast;
    logic [0:0]            m_axis_tuser;

    logic [31:0]           frame_word_cnt;
    logic                  frame_done;

    // Память входного кадра и очередь эталонных слов
    logic [DATA_WIDTH-1:0] frame_mem [0:TOTAL_PIXELS-1];
    logic [OUT_WIDTH-1:0]  exp_words [$];

    int     out_fd;
    int     pix_idx;
    int     rx_cnt;
    int     err_cnt;
    int     cycle_cnt;
    bit     send_done;
    bit     eof_seen;
    bit     frame_done_seen;

    // Инстанцирование тестируемого конвейера (DUT)
    lossless_compressor_top #(
        .DATA_WIDTH   (DATA_WIDTH),
        .PIXEL_WIDTH  (PIXEL_WIDTH),
        .K            (K),
        .Q_LIMIT      (Q_LIMIT),
        .OUT_WIDTH    (OUT_WIDTH),
        .FRAME_HEIGHT (HEIGHT)
    ) dut (
        .axi_clk        (axi_clk),
        .aresetn        (aresetn),
        .s_axis_tvalid  (s_axis_tvalid),
        .s_axis_tdata   (s_axis_tdata),
        .s_axis_tlast   (s_axis_tlast),
        .s_axis_tuser   (s_axis_tuser),
        .s_axis_tready  (s_axis_tready),
        .m_axis_tready  (m_axis_tready),
        .m_axis_tvalid  (m_axis_tvalid),
        .m_axis_tdata   (m_axis_tdata),
        .m_axis_tlast   (m_axis_tlast),
        .m_axis_tuser   (m_axis_tuser),
        .frame_word_cnt (frame_word_cnt),
        .frame_done     (frame_done)
    );

    // Генерация тактового сигнала
    initial axi_clk = 1'b0;
    always #(CLK_HALF_PERIOD) axi_clk = ~axi_clk;

    // Загрузка тестовых векторов и управление сбросом
    initial begin
        int exp_fd;
        logic [OUT_WIDTH-1:0] tmp_word;

        $display("[TB] Загрузка input_frame.hex (%0d пикселей)...", TOTAL_PIXELS);
        $readmemh("input_frame.hex", frame_mem);

        exp_fd = $fopen("expected_compressed.hex", "r");
        if (exp_fd == 0) begin
            $fatal(1, "[TB] Не найден expected_compressed.hex! Сначала запусти: python sim_verify.py generate");
        end
        while (!$feof(exp_fd)) begin
            if ($fscanf(exp_fd, "%h\n", tmp_word) == 1) begin
                exp_words.push_back(tmp_word);
            end
        end
        $fclose(exp_fd);
        $display("[TB] Загружен эталон: %0d слов (32 бит).", exp_words.size());

        out_fd = $fopen("actual_compressed.hex", "w");
        if (out_fd == 0) begin
            $fatal(1, "[TB] Не удалось открыть actual_compressed.hex на запись.");
        end

        // Начальный сброс
        aresetn = 1'b0;
        repeat (10) @(posedge axi_clk);
        aresetn = 1'b1;
        $display("[TB] Сброс снят, запуск потока 1920x1080...");

        // Ждём завершения передачи и приёма EOF
        wait (eof_seen);
        repeat (10) @(posedge axi_clk);
        $fclose(out_fd);

        // Итоговые проверки
        if (rx_cnt != exp_words.size()) begin
            $error("[TB] Несовпадение числа слов: получено %0d, ожидалось %0d", rx_cnt, exp_words.size());
            err_cnt++;
        end
        if (frame_word_cnt != rx_cnt) begin
            $error("[TB] frame_word_cnt (%0d) != rx_cnt (%0d)", frame_word_cnt, rx_cnt);
            err_cnt++;
        end
        if (!frame_done_seen) begin
            $error("[TB] Не зафиксирован импульс frame_done!");
            err_cnt++;
        end

        $display("========================================================");
        $display("[TB] Принято 32-бит слов: %0d (frame_word_cnt = %0d)", rx_cnt, frame_word_cnt);
        $display("[TB] Тактов симуляции:    %0d", cycle_cnt);
        if (err_cnt == 0) begin
            $display("[TB] РЕЗУЛЬТАТ: PASS (0 ошибок, 100%% совпадение бит-в-бит!)");
        end else begin
            $display("[TB] РЕЗУЛЬТАТ: FAIL (ошибок: %0d)", err_cnt);
        end
        $display("========================================================");
        $finish;
    end

    // Драйвер Slave AXI4-Stream (имитация MIPI CSI-2 RX)
    always_ff @(posedge axi_clk or negedge aresetn) begin
        if (!aresetn) begin
            s_axis_tvalid <= 1'b0;
            s_axis_tdata  <= '0;
            s_axis_tlast  <= 1'b0;
            s_axis_tuser  <= 1'b0;
            pix_idx       <= 0;
            send_done     <= 1'b0;
            cycle_cnt     <= 0;
        end else begin
            cycle_cnt <= cycle_cnt + 1;

            // Обновляем выход только если шина пуста или текущий пиксель принят
            if (!s_axis_tvalid || s_axis_tready) begin
                if (pix_idx < TOTAL_PIXELS) begin
                    // Периодическая пауза источника (пустой такт tvalid=0)
                    if (ENABLE_STRESS && ((cycle_cnt % 37) == 0)) begin
                        s_axis_tvalid <= 1'b0;
                        s_axis_tlast  <= 1'b0;
                        s_axis_tuser  <= 1'b0;
                    end else begin
                        s_axis_tvalid <= 1'b1;
                        s_axis_tdata  <= frame_mem[pix_idx];
                        s_axis_tuser  <= (pix_idx == 0) ? 1'b1 : 1'b0;
                        s_axis_tlast  <= (((pix_idx + 1) % WIDTH) == 0) ? 1'b1 : 1'b0;
                        pix_idx       <= pix_idx + 1;
                    end
                end else begin
                    s_axis_tvalid <= 1'b0;
                    s_axis_tlast  <= 1'b0;
                    s_axis_tuser  <= 1'b0;
                    send_done     <= 1'b1;
                end
            end
        end
    end

    // Генератор Backpressure (m_axis_tready) и монитор выхода
    always_ff @(posedge axi_clk or negedge aresetn) begin
        if (!aresetn) begin
            m_axis_tready   <= 1'b0;
            rx_cnt          <= 0;
            err_cnt         <= 0;
            eof_seen        <= 1'b0;
            frame_done_seen <= 1'b0;
        end else begin
            // Периодически опускаем готовность приёмника для проверки backpressure
            if (ENABLE_STRESS) begin
                m_axis_tready <= ((cycle_cnt % 19) != 0) && ((cycle_cnt % 43) != 0);
            end else begin
                m_axis_tready <= 1'b1;
            end

            if (frame_done) begin
                frame_done_seen <= 1'b1;
            end

            if (m_axis_tvalid && m_axis_tready) begin
                $fwrite(out_fd, "%08x\n", m_axis_tdata);

                if (rx_cnt == 0 && m_axis_tuser[0] !== 1'b1) begin
                    $error("[TB] Нет SOF (m_axis_tuser) на первом слове!");
                    err_cnt <= err_cnt + 1;
                end
                if (rx_cnt > 0 && m_axis_tuser[0] !== 1'b0) begin
                    $error("[TB] Лишний SOF на слове #%0d!", rx_cnt);
                    err_cnt <= err_cnt + 1;
                end

                if (rx_cnt < exp_words.size()) begin
                    if (m_axis_tdata !== exp_words[rx_cnt]) begin
                        if (err_cnt < 10) begin
                            $error("[TB] Слово #%0d: RTL=0x%08x != Golden=0x%08x",
                                   rx_cnt, m_axis_tdata, exp_words[rx_cnt]);
                        end
                        err_cnt <= err_cnt + 1;
                    end
                end else begin
                    $error("[TB] Лишнее слово #%0d: 0x%08x", rx_cnt, m_axis_tdata);
                    err_cnt <= err_cnt + 1;
                end

                if (m_axis_tlast) begin
                    eof_seen <= 1'b1;
                end
                rx_cnt <= rx_cnt + 1;
            end
        end
    end

endmodule