`timescale 1ns / 1ps

module dpcm_1d #(
    parameter int DATA_WIDTH  = 16,
    parameter int PIXEL_WIDTH = 14
)(
    input  logic                    axi_clk,
    input  logic                    aresetn,

    // Slave AXI4-Stream (напрямую от MIPI CSI-2 RX Subsystem, RAW14 в [13:0])
    input  logic                    s_axis_tvalid,
    input  logic [DATA_WIDTH-1:0]   s_axis_tdata,
    input  logic                    s_axis_tlast,   // End of Line (EOL)
    input  logic [0:0]              s_axis_tuser,   // Start of Frame (SOF)
    output logic                    s_axis_tready,

    // Master AXI4-Stream (в модуль golomb_rice_encoder)
    input  logic                    m_axis_tready,
    output logic                    m_axis_tvalid,
    output logic [DATA_WIDTH-1:0]   m_axis_tdata,   // Знаковая дельта или опорный пиксель
    output logic                    m_axis_tlast,
    output logic [0:0]              m_axis_tuser,
    output logic                    m_axis_is_ref   // 1 = опорный пиксель строки/кадра
);

    logic [DATA_WIDTH-1:0] previous_pixel; // предыдущий пиксель
    logic [DATA_WIDTH-1:0] current_pixel; // текущий пиксель
    logic                  is_first_pixel; // флаг, который следит за первыми пикселями

    // Берутся только 14 бит, старшие 2 бита гарантированно обнуляем
    assign current_pixel = {{(DATA_WIDTH - PIXEL_WIDTH){1'b0}}, s_axis_tdata[PIXEL_WIDTH-1:0]};

    // Готовность принять пиксель,проверка того, что выходной регистр пуст ИЛИ приёмник готов забрать данные
    assign s_axis_tready = !m_axis_tvalid || m_axis_tready;

    // Опорный регистр предыдущего пикселя (опорный - это пиксель, с которого начиается новая строчка)
    always_ff @(posedge axi_clk or negedge aresetn) begin
        if (!aresetn) begin
            previous_pixel <= '0;
        end else if (s_axis_tvalid && s_axis_tready) begin // проверка: готовы ли принять новый пиксель и есть уже текущий
            previous_pixel <= current_pixel; // текущее значение пикселя становится предыдущим
        end
    end

    // Конвейер вычисления 1D-дельты
    always_ff @(posedge axi_clk or negedge aresetn) begin
        if (!aresetn) begin
            m_axis_tvalid  <= 1'b0;
            m_axis_tdata   <= '0;
            m_axis_tlast   <= 1'b0;
            m_axis_tuser   <= 1'b0;
            m_axis_is_ref  <= 1'b0;
            is_first_pixel <= 1'b1;
        end else if (s_axis_tready) begin
            m_axis_tvalid <= s_axis_tvalid;

            if (s_axis_tvalid) begin
                m_axis_tlast   <= s_axis_tlast;
                m_axis_tuser   <= s_axis_tuser;
                // Если текущий пиксель последний в строке, следующий будет опорным
                is_first_pixel <= s_axis_tlast;

                if (is_first_pixel || s_axis_tuser[0]) begin //проверка на первый/опорный пиксель в строчке или кадра (s_axis_tuser[0])
                    m_axis_tdata  <= current_pixel;
                    m_axis_is_ref <= 1'b1;
                end else begin
                    m_axis_tdata  <= current_pixel - previous_pixel;
                    m_axis_is_ref <= 1'b0;
                end
            end
        end
    end

endmodule