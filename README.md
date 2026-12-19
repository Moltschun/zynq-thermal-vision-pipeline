<div align="center">

# Zynq Thermal Vision Pipeline

**Аппаратно-программная система потокового захвата и сжатия без потерь  
14-битных тепловизионных данных по тракту MIPI CSI-2 → FPGA → HDMI → USB 3.0**

![Status](https://img.shields.io/badge/status-research%20prototype-yellow?style=for-the-badge)
![License](https://img.shields.io/badge/license-MIT-green?style=for-the-badge)
![Platform](https://img.shields.io/badge/platform-Xilinx%20Zynq--7000-fe5000?style=for-the-badge)
![RTL](https://img.shields.io/badge/RTL-SystemVerilog-1f6feb?style=for-the-badge)
![Vivado](https://img.shields.io/badge/EDA-AMD%20Vivado-c00000?style=for-the-badge)

![Sensor](https://img.shields.io/badge/sensor-DALI%20ZE1920NT-555555?style=for-the-badge)
![Interface](https://img.shields.io/badge/interface-MIPI%20CSI--2%20%7C%20HDMI%20TMDS-0a7ea4?style=for-the-badge)
![USB](https://img.shields.io/badge/bridge-MS2130%20%7C%20USB%203.0-6f42c1?style=for-the-badge)
![Host](https://img.shields.io/badge/host-C%2FC%2B%2B%20%7C%20libhsdaoh%20%7C%20Linux-2ea043?style=for-the-badge)

</div>

---

## О проекте

Система предназначена для захвата необработанного 14-битного радиометрического потока с тепловизионного модуля **DALI ZE1920NT** в обход штатного видеопроцессора камеры, потокового сжатия **строго без потерь** и передачи данных на ПК.

Обработка выполняется целиком в программируемой логике **Xilinx Zynq-7000 (PL-only)** — без использования ядер ARM Cortex-A9, внешней DDR-памяти и операционной системы на стороне ПЛИС.

### Проблема

- Штатный тракт на базе Rockchip RV1126 снижает частоту кадров с 50 до 25 Гц и применяет сжатие H.264/H.265/MJPEG с потерями. Нелинейное квантование и DCT разрушают радиометрическую калибровку АЦП (погрешность до 0.30–0.49 °C).
- Несжатый поток RAW16 1920×1080 @ 50 Гц требует **1.65888 Гбит/с (207.36 МБ/с)**, что превышает реальную пропускную способность доступных мостов HDMI → USB 3.0.
- Микросхема **MS2130** в штатном режиме выполняет преобразование RGB → YCbCr 4:2:2 и субдискретизацию цветности, что недопустимо для передачи произвольных битовых данных.

### Решение

- Перехват сырого потока **MIPI CSI-2 RAW14** непосредственно в ПЛИС.
- Потоковое сжатие без потерь: **1D DPCM + ZigZag + код Голомба–Райса**.
- Упаковка сжатого потока в псевдовидеокадр HDMI и передача через **MS2130** в прозрачном режиме (`hsdaoh` transparent mode, нативный YCbCr 4:2:2).
- Приём и декодирование на ПК через `libhsdaoh` / `libusb-1.0` с побитовой проверкой целостности.

---

## Архитектура тракта данных

```mermaid
flowchart LR
    CAM["DALI ZE1920NT<br/>MIPI CSI-2 RAW14<br/>4-lane D-PHY"] --> RX["MIPI CSI-2 RX<br/>Subsystem"]
    RX --> FMT["Data Formatter<br/>RAW14 → RAW16"]
    FMT --> CDC["Async FIFO (CDC)<br/>домен сенсора → домен PL"]
    CDC --> DPCM["1D DPCM<br/>Δ = P[i] − P[i−1]"]
    DPCM --> GR["ZigZag + Golomb-Rice<br/>K = 3, Q_LIMIT = 16"]
    GR --> PACK["Bit Packer<br/>32-битные слова"]
    PACK --> PKT["Packetizer<br/>заголовок + CRC16"]
    PKT --> OUT["Elastic FIFO<br/>32 → 16 бит"]
    OUT --> HDMI["HDMI TX<br/>TMDS, YCbCr 4:2:2"]
    HDMI --> MS["MS2130<br/>USB 3.0, прозрачный YUY2"]
    MS --> HOST["Host PC<br/>libhsdaoh → декодер"]
```

### Функциональные блоки

| Блок | Назначение |
|---|---|
| **MIPI CSI-2 RX** | Приём 4 линий D-PHY, формирование AXI4-Stream RAW14 |
| **Data Formatter** | Выравнивание RAW14 до RAW16 |
| **Async FIFO (CDC)** | Перенос данных между тактовыми доменами с указателями в коде Грея |
| **1D DPCM** | Горизонтальная разность соседних пикселей; первый пиксель строки — опорный |
| **ZigZag + Golomb-Rice** | Знаковое отображение и энтропийное кодирование переменной длины |
| **Bit Packer** | Упаковка кодов переменной длины в 32-битные слова |
| **Packetizer** | Разметка кадров: заголовок, счётчик кадров, CRC16 |
| **Elastic FIFO + 32→16** | Согласование с 16-битным потоком HDMI и сглаживание неравномерности |
| **HDMI TX** | Формирование TMDS-кадра и AVI InfoFrame YCbCr 4:2:2 |
| **MS2130 + libhsdaoh** | Передача 16-битных слов в UVC YUY2 без цветовой обработки |

---

## Ключевые параметры

| Параметр | Значение |
| :--- | :--- |
| Тепловизионный модуль | DALI ZE1920NT, неохлаждаемый микроболометр |
| Входной интерфейс | MIPI CSI-2, 4-lane D-PHY, RAW14 |
| Разрешение и частота | 1920 × 1080 @ 50 Гц |
| Вычислительная платформа | Xilinx Zynq-7000, PL-only (отладочная плата: Smart Zynq SP2, XC7Z020) |
| Метод сжатия | 1D DPCM + ZigZag + Golomb-Rice, `K = 3`, `Q_LIMIT = 16` |
| Выходной интерфейс | HDMI 1.4 TX (TMDS), YCbCr 4:2:2, 16 бит на пиксель транспорта |
| Мост HDMI → USB | MacroSilicon MS2130 / MS2130S, transparent mode |
| Хост-платформа | Linux, C/C++, `libhsdaoh`, `libusb-1.0` |
| Радиометрическая погрешность | 0.00 °C (восстановление бит-в-бит — целевое требование) |
| Задержка 1D DPCM в PL | 1 такт, без строчных буферов BRAM |

> **Примечание по исследованиям:** предварительные оценки энтропии на выборке 2648 преобразованных кадров дали 1.672 бит/пикс (RAW) и 0.499 бит/пикс (после 1D DPCM) в среднем по кадрам. Перед финальными выводами о коэффициенте сжатия и выборе `K` эти оценки необходимо повторить на исходных RAW14-кадрах с камеры.

---

## Текущий статус

Статус отражает фактическое содержимое репозитория на текущий момент.

| Компонент | Статус | Комментарий |
|---|---|---|
| 1D DPCM (`dpcm_1d.sv`) | ✅ Реализовано | Задержка 1 такт, опорный пиксель строки |
| Golomb-Rice (`golomb_rice_encoder.sv`) | ✅ Реализовано | `K = 3`, `Q_LIMIT = 16`, escape-режим |
| Bit Packer (`bit_packer.sv`) | ✅ Реализовано | Упаковка в 32-битные слова, `frame_word_cnt`, `frame_done` |
| Тестбенч компрессора | ✅ Реализовано | Побитовая проверка на кадре 1920×1080 |
| Packetizer: заголовок и CRC16 | 📋 Запланировано | В текущем RTL ещё не реализованы |
| MIPI CSI-2 RX + Formatter RAW14→16 | 📋 Запланировано | Следующий крупный блок после запуска HDMI-тракта |
| Входной Async FIFO (CDC) | 📋 Запланировано | Между доменом сенсора и внутренним доменом PL |
| Выходной FIFO + 32→16 | 📋 Запланировано | Согласование с `hsdaoh_core` |
| HDMI TX (порт `hsdaoh-fpga` на Xilinx) | 🧪 В работе | Референс выбран; нужен порт Gowin-примитивов на Xilinx |
| Host-приложение и декодер | 📋 Запланировано | `libhsdaoh` выбран в качестве основы |
| Несущая печатная плата | 📋 Запланировано | Отладка ведётся на Smart Zynq SP2 |

---

## Структура репозитория

```text
zynq-thermal-vision-pipeline/
├── hw/
│   ├── rtl/
│   │   ├── lossless_compressor_top.sv  # Верхний уровень компрессора
│   │   ├── dpcm_1d.sv                  # 1D DPCM-предиктор
│   │   ├── golomb_rice_encoder.sv      # ZigZag + Golomb-Rice
│   │   └── bit_packer.sv               # Упаковка в 32-битные слова
│   ├── tb/
│   │   └── tb_lossless_compressor.sv   # Побитовая верификация
│   ├── constraints/                    # XDC-ограничения (в разработке)
│   └── bd/                             # Block Design / TCL (в разработке)
├── sw/
│   ├── app/                            # Передача и декодирование кадров (в разработке)
│   └── linux/                          # Linux-часть захвата (в разработке)
├── scripts/                            # Скрипты сборки и анализа (в разработке)
├── docs/
│   └── Структурная схема.svg           # Структурная схема
├── LICENSE
└── README.md
```

### Референсные проекты

- [steve-m/hsdaoh](https://github.com/steve-m/hsdaoh) — библиотека захвата данных через MS2130 и прозрачный режим YUY2.
- [steve-m/hsdaoh-fpga](https://github.com/steve-m/hsdaoh-fpga) — референсная FPGA-реализация HDMI-передатчика и линейного протокола для MS2130.
- [hdl-util/hdmi](https://github.com/hdl-util/hdmi) — открытый HDMI 1.4b передатчик, основа для порта TMDS-сериализатора на Xilinx.

---

## План развития

- [x] RTL компрессора без потерь: 1D DPCM + Golomb-Rice + Bit Packer
- [x] Тестбенч с побитовой проверкой кадра 1920×1080
- [ ] Порт HDMI TX (`hsdaoh_core` + `common/hdmi`) на Xilinx Zynq-7000
- [ ] Запуск тестового счётчика через MS2130 и проверка `hsdaoh_test` на ПК
- [ ] Проверка побитовой прозрачности тракта HDMI → MS2130 → `libhsdaoh`
- [ ] Выходной FIFO, преобразование 32→16 и кадровый протокол (заголовок + CRC16)
- [ ] Host-приложение: захват, сборка кадров, декодер Голомба–Райса и 1D DPCM
- [ ] Сквозная верификация: тестовый кадр → сжатие → HDMI → ПК → восстановление бит-в-бит
- [ ] MIPI CSI-2 RX, Formatter RAW14→RAW16 и входной CDC FIFO
- [ ] Повторная оценка энтропии и выбор `K` на реальных RAW14-кадрах
- [ ] Натурные испытания с DALI ZE1920NT и несущей платой

---

## Стек и инструменты

- **HDL:** SystemVerilog / Verilog
- **САПР:** AMD Vivado (Zynq-7000)
- **Отладочные платы:** Smart Zynq SP2 (XC7Z020), в перспективе Zybo Z7
- **Интерфейсы:** MIPI CSI-2 D-PHY, HDMI TMDS, USB 3.0
- **ПО хоста:** C/C++, `libhsdaoh`, `libusb-1.0`, `libuvc`, CMake
- **ОС для отладки:** Linux (Arch/Omarchy, Debian 13)

---

## Лицензия

Проект распространяется под лицензией **MIT**. Подробности — в файле [LICENSE](LICENSE).
