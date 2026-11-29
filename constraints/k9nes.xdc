# K9+ (XC7A50T-FGG484) NES console constraints.

set_property PACKAGE_PIN W19 [get_ports clk_25m]
set_property IOSTANDARD LVCMOS33 [get_ports clk_25m]
create_clock -name board_clk_25m -period 40.000 [get_ports clk_25m]
# The clock input feeds three MMCMs of clock column X0; the matching
# CLOCK_DEDICATED_ROUTE BACKBONE is applied after synthesis in build.tcl.

# Base board keys (active low) and core board LEDs.
# XI050CD all_test/src/top.xdc: exter_io2[0] = N4, TF-side expansion H1.
# Use expansion rather than R16 (board USB-UART RX: possible TX contention).
# Pull up while the ESP32 is absent; input is 3.3V only.
set_property -dict {PACKAGE_PIN N4 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports pad_uart_rx]
set_false_path -from [get_ports pad_uart_rx]

set_property PACKAGE_PIN V18 [get_ports {key_n[0]}]
set_property PACKAGE_PIN V19 [get_ports {key_n[1]}]
set_property PACKAGE_PIN U18 [get_ports {key_n[2]}]
set_property PACKAGE_PIN P16 [get_ports {key_n[3]}]
set_property IOSTANDARD LVCMOS33 [get_ports {key_n[*]}]
set_property PULLUP TRUE [get_ports {key_n[*]}]
set_false_path -from [get_ports {key_n[*]}]

set_property PACKAGE_PIN P17 [get_ports {led[0]}]
set_property PACKAGE_PIN V20 [get_ports {led[1]}]
set_property IOSTANDARD LVCMOS33 [get_ports {led[*]}]
set_property DRIVE 4 [get_ports {led[*]}]
set_property SLEW SLOW [get_ports {led[*]}]
set_false_path -to [get_ports {led[*]}]

# HDMI (direct TMDS from bank 13).
set_property PACKAGE_PIN Y8  [get_ports tmds_clk_p]
set_property PACKAGE_PIN Y7  [get_ports tmds_clk_n]
set_property PACKAGE_PIN V9  [get_ports {tmds_d_p[0]}]
set_property PACKAGE_PIN V8  [get_ports {tmds_d_n[0]}]
set_property PACKAGE_PIN W9  [get_ports {tmds_d_p[1]}]
set_property PACKAGE_PIN Y9  [get_ports {tmds_d_n[1]}]
set_property PACKAGE_PIN AA8 [get_ports {tmds_d_p[2]}]
set_property PACKAGE_PIN AB8 [get_ports {tmds_d_n[2]}]
set_property IOSTANDARD TMDS_33 [get_ports {tmds_clk_p tmds_clk_n tmds_d_p[*] tmds_d_n[*]}]

# SDRAM M12L64322A, 32 bit.  CS#, CKE and DQM are hard-wired on the board.
set_property PACKAGE_PIN C19 [get_ports sdram_clk]
set_property PACKAGE_PIN C14 [get_ports sdram_we_n]
set_property PACKAGE_PIN D16 [get_ports sdram_cas_n]
set_property PACKAGE_PIN F13 [get_ports sdram_ras_n]
set_property PACKAGE_PIN F16 [get_ports {sdram_ba[0]}]
set_property PACKAGE_PIN D15 [get_ports {sdram_ba[1]}]
set_property PACKAGE_PIN F14 [get_ports {sdram_addr[0]}]
set_property PACKAGE_PIN D14 [get_ports {sdram_addr[1]}]
set_property PACKAGE_PIN E14 [get_ports {sdram_addr[2]}]
set_property PACKAGE_PIN E17 [get_ports {sdram_addr[3]}]
set_property PACKAGE_PIN D19 [get_ports {sdram_addr[4]}]
set_property PACKAGE_PIN F18 [get_ports {sdram_addr[5]}]
set_property PACKAGE_PIN D17 [get_ports {sdram_addr[6]}]
set_property PACKAGE_PIN F19 [get_ports {sdram_addr[7]}]
set_property PACKAGE_PIN E18 [get_ports {sdram_addr[8]}]
set_property PACKAGE_PIN E16 [get_ports {sdram_addr[9]}]
set_property PACKAGE_PIN F15 [get_ports {sdram_addr[10]}]
set_property PACKAGE_PIN A13 [get_ports {sdram_dq[0]}]
set_property PACKAGE_PIN A19 [get_ports {sdram_dq[1]}]
set_property PACKAGE_PIN B13 [get_ports {sdram_dq[2]}]
set_property PACKAGE_PIN A20 [get_ports {sdram_dq[3]}]
set_property PACKAGE_PIN C13 [get_ports {sdram_dq[4]}]
set_property PACKAGE_PIN C18 [get_ports {sdram_dq[5]}]
set_property PACKAGE_PIN B18 [get_ports {sdram_dq[6]}]
set_property PACKAGE_PIN A18 [get_ports {sdram_dq[7]}]
set_property PACKAGE_PIN D22 [get_ports {sdram_dq[8]}]
set_property PACKAGE_PIN E19 [get_ports {sdram_dq[9]}]
set_property PACKAGE_PIN E21 [get_ports {sdram_dq[10]}]
set_property PACKAGE_PIN F21 [get_ports {sdram_dq[11]}]
set_property PACKAGE_PIN E22 [get_ports {sdram_dq[12]}]
set_property PACKAGE_PIN F20 [get_ports {sdram_dq[13]}]
set_property PACKAGE_PIN G22 [get_ports {sdram_dq[14]}]
set_property PACKAGE_PIN G21 [get_ports {sdram_dq[15]}]
set_property PACKAGE_PIN A14 [get_ports {sdram_dq[16]}]
set_property PACKAGE_PIN B17 [get_ports {sdram_dq[17]}]
set_property PACKAGE_PIN C17 [get_ports {sdram_dq[18]}]
set_property PACKAGE_PIN A15 [get_ports {sdram_dq[19]}]
set_property PACKAGE_PIN B16 [get_ports {sdram_dq[20]}]
set_property PACKAGE_PIN B15 [get_ports {sdram_dq[21]}]
set_property PACKAGE_PIN A16 [get_ports {sdram_dq[22]}]
set_property PACKAGE_PIN C15 [get_ports {sdram_dq[23]}]
set_property PACKAGE_PIN A21 [get_ports {sdram_dq[24]}]
set_property PACKAGE_PIN C20 [get_ports {sdram_dq[25]}]
set_property PACKAGE_PIN B21 [get_ports {sdram_dq[26]}]
set_property PACKAGE_PIN C22 [get_ports {sdram_dq[27]}]
set_property PACKAGE_PIN B22 [get_ports {sdram_dq[28]}]
set_property PACKAGE_PIN D20 [get_ports {sdram_dq[29]}]
set_property PACKAGE_PIN B20 [get_ports {sdram_dq[30]}]
set_property PACKAGE_PIN D21 [get_ports {sdram_dq[31]}]
set_property IOSTANDARD LVCMOS33 [get_ports {sdram_clk sdram_we_n sdram_cas_n sdram_ras_n sdram_ba[*] sdram_addr[*] sdram_dq[*]}]
set_property SLEW FAST [get_ports {sdram_clk sdram_we_n sdram_cas_n sdram_ras_n sdram_ba[*] sdram_addr[*] sdram_dq[*]}]
set_property DRIVE 12 [get_ports {sdram_clk sdram_we_n sdram_cas_n sdram_ras_n sdram_ba[*] sdram_addr[*] sdram_dq[*]}]
# All SDRAM I/O is registered in IOBs; the clock phase is calibrated on the
# board (CMD_PHASE + CMD_BIST), so the pad paths are not timed here.
set_false_path -to [get_ports {sdram_we_n sdram_cas_n sdram_ras_n sdram_ba[*] sdram_addr[*] sdram_dq[*]}]
set_false_path -from [get_ports {sdram_dq[*]}]

# MicroSD in SPI mode (DAT0=MISO, CMD=MOSI, DAT3=CS).
set_property PACKAGE_PIN T4 [get_ports sd_cs_n]
set_property PACKAGE_PIN R4 [get_ports sd_mosi]
set_property PACKAGE_PIN N5 [get_ports sd_sck]
set_property PACKAGE_PIN P6 [get_ports sd_miso]
set_property IOSTANDARD LVCMOS33 [get_ports {sd_cs_n sd_mosi sd_sck sd_miso}]
set_property PULLUP TRUE [get_ports {sd_miso sd_mosi sd_cs_n}]
set_property SLEW FAST [get_ports {sd_cs_n sd_mosi sd_sck}]
set_false_path -to [get_ports {sd_cs_n sd_mosi sd_sck}]
set_false_path -from [get_ports sd_miso]

# RGMII Ethernet PHY 0 (RJ45 behind U11), as in the verified FM radio design.
set_property PACKAGE_PIN W4 [get_ports eth_tx_clk]
set_property PACKAGE_PIN V4 [get_ports eth_rx_clk]
set_property PACKAGE_PIN Y4 [get_ports eth_tx_ctl]
set_property PACKAGE_PIN AA1 [get_ports eth_rx_ctl]
set_property PACKAGE_PIN AA3 [get_ports {eth_tx_data[0]}]
set_property PACKAGE_PIN AA4 [get_ports {eth_tx_data[1]}]
set_property PACKAGE_PIN AB5 [get_ports {eth_tx_data[2]}]
set_property PACKAGE_PIN AA5 [get_ports {eth_tx_data[3]}]
set_property PACKAGE_PIN AB1 [get_ports {eth_rx_data[0]}]
set_property PACKAGE_PIN AB2 [get_ports {eth_rx_data[1]}]
set_property PACKAGE_PIN Y3  [get_ports {eth_rx_data[2]}]
set_property PACKAGE_PIN AB3 [get_ports {eth_rx_data[3]}]
set_property PACKAGE_PIN W21 [get_ports eth_mdc]
set_property PACKAGE_PIN Y22 [get_ports eth_mdio]
set_property IOSTANDARD LVCMOS33 [get_ports {eth_tx_clk eth_rx_clk eth_tx_ctl eth_rx_ctl eth_tx_data[*] eth_rx_data[*] eth_mdc eth_mdio}]
set_property DRIVE 8 [get_ports {eth_tx_clk eth_tx_ctl eth_tx_data[*]}]
set_property SLEW FAST [get_ports {eth_tx_clk eth_tx_ctl eth_tx_data[*]}]
set_property PACKAGE_PIN W22 [get_ports eth_rst_n]
set_property IOSTANDARD LVCMOS33 [get_ports eth_rst_n]
create_clock -name phy0_rx_clk -period 8.000 [get_ports eth_rx_clk]
set_false_path -from [get_ports {eth_rx_ctl eth_rx_data[*]}]
set_false_path -to [get_ports {eth_tx_clk eth_tx_ctl eth_tx_data[*] eth_rst_n eth_mdc eth_mdio}]

# Configuration SPI flash (MX25L12845G), used after configuration for core
# images; CCLK goes through STARTUPE2.
set_property PACKAGE_PIN T19 [get_ports flash_cs_n]
set_property PACKAGE_PIN P22 [get_ports flash_mosi]
set_property PACKAGE_PIN R22 [get_ports flash_miso]
set_property PACKAGE_PIN P21 [get_ports flash_wp_n]
set_property PACKAGE_PIN R21 [get_ports flash_hold_n]
set_property IOSTANDARD LVCMOS33 [get_ports {flash_cs_n flash_mosi flash_miso flash_wp_n flash_hold_n}]
set_false_path -to [get_ports {flash_cs_n flash_mosi flash_wp_n flash_hold_n}]
set_false_path -from [get_ports flash_miso]
set_property BITSTREAM.CONFIG.CONFIGFALLBACK ENABLE [current_design]
# Only the ICAP_X0Y0 site is active by default; at X0Y1 the warm-boot
# commands were silently ignored.
set_property LOC ICAP_X0Y0 [get_cells -hierarchical -filter {REF_NAME == ICAPE2}]

set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 1 [current_design]
set_property CONFIG_MODE SPIx1 [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 50 [current_design]
set_property BITSTREAM.CONFIG.SPI_32BIT_ADDR NO [current_design]
set_property BITSTREAM.CONFIG.UNUSEDPIN PULLNONE [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property CFGBVS VCCO [current_design]

# Clock domains.  NES/SDRAM clocks share one MMCM and are timed together; the
# HDMI, Ethernet and IDELAY reference domains only meet through BRAMs, XPM
# FIFOs and synchronizers.
set_clock_groups -asynchronous \
    -group [get_clocks -of_objects [get_pins {clocks/nes_mmcm/CLKOUT0 clocks/nes_mmcm/CLKOUT1 clocks/nes_mmcm/CLKOUT2}]] \
    -group [get_clocks -of_objects [get_pins {clocks/hdmi_mmcm/CLKOUT0 clocks/hdmi_mmcm/CLKOUT1}]] \
    -group [get_clocks phy0_rx_clk] \
    -group [get_clocks -of_objects [get_pins clocks/ref_mmcm/CLKOUT0]]

# NES clock -> SDRAM controller.  sdram_k9 samples CPU/PPU/loader requests only
# in slot cycle c0, which is re-aligned to clkref and always falls exactly three
# SDRAM clocks after the NES clock edge that launched the request (the next NES
# edge is a further four SDRAM clocks away).  clkref itself is sampled every
# cycle, so the slot counter and its sampler keep single-cycle timing.
set_multicycle_path -setup 3 \
    -from [get_clocks -of_objects [get_pins clocks/nes_mmcm/CLKOUT0]] \
    -to [get_cells -hierarchical -filter {NAME =~ sdram/* && NAME !~ sdram/cycle_reg* && NAME !~ sdram/clkref_r_reg*}]
set_multicycle_path -hold 2 \
    -from [get_clocks -of_objects [get_pins clocks/nes_mmcm/CLKOUT0]] \
    -to [get_cells -hierarchical -filter {NAME =~ sdram/* && NAME !~ sdram/cycle_reg* && NAME !~ sdram/clkref_r_reg*}]
