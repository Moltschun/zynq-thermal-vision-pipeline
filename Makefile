# Reproducible simulation flow for the lossless compressor pipeline.
#
#   make lint     verilator lint of the RTL
#   make vectors  regenerate test vectors with the Python golden model
#   make sim      run the RTL testbench (iverilog + vvp)
#   make verify   compare the RTL output against the golden model, bit for bit
#   make bench    entropy and Golomb-Rice k sweep on the generated frame

IVERILOG  ?= iverilog
VVP       ?= vvp
VERILATOR ?= verilator
PYTHON    ?= python3

RTL := hw/rtl/dpcm_1d.sv \
       hw/rtl/golomb_rice_encoder.sv \
       hw/rtl/bit_packer.sv \
       hw/rtl/lossless_compressor_top.sv
TB     := hw/tb/tb_lossless_compressor.sv
BUILD  := build

# Keep in sync with the localparams in hw/tb/tb_lossless_compressor.sv.
WIDTH   ?= 1920
HEIGHT  ?= 1080
PATTERN ?= gradient

.PHONY: all lint vectors sim verify bench clean

all: lint sim

lint:
	$(VERILATOR) --lint-only -Wall -Wno-EOFNEWLINE -Wno-UNUSEDSIGNAL \
		--top-module lossless_compressor_top $(RTL)

vectors:
	$(PYTHON) sim/golden_model.py generate --width $(WIDTH) --height $(HEIGHT) \
		--pattern $(PATTERN) --out-dir $(BUILD)

$(BUILD)/tb: $(RTL) $(TB)
	@mkdir -p $(BUILD)
	$(IVERILOG) -g2012 -o $@ $(TB) $(RTL)

# The testbench reads and writes its vectors in the working directory.
sim: vectors $(BUILD)/tb
	cd $(BUILD) && $(VVP) tb

verify:
	$(PYTHON) sim/golden_model.py check \
		--actual $(BUILD)/actual_compressed.hex \
		--expected $(BUILD)/expected_compressed.hex

bench:
	$(PYTHON) sim/golden_model.py bench --width $(WIDTH) --height $(HEIGHT) \
		--pattern $(PATTERN)

clean:
	rm -rf $(BUILD)
