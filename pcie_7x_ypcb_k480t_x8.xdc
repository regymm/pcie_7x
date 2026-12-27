# Kintex-7 XC7K480T-2FFG1156 (YPCB-00338-1P1) PCIe Gen2 x8 pinout (Quad 116 + Quad 115)

# 100 MHz PCIe Refclk (Quad 116 MGTREFCLK0)
set_property PACKAGE_PIN J8 [get_ports {sys_clk_p}]
set_property PACKAGE_PIN J7 [get_ports {sys_clk_n}]

# PCIe x8 GTX Lanes (Quad 116: lanes 0..3, Quad 115: lanes 4..7)
set_property PACKAGE_PIN F2 [get_ports {pci_exp_txp[0]}]
set_property PACKAGE_PIN F1 [get_ports {pci_exp_txn[0]}]
set_property PACKAGE_PIN H6 [get_ports {pci_exp_rxp[0]}]
set_property PACKAGE_PIN H5 [get_ports {pci_exp_rxn[0]}]

set_property PACKAGE_PIN H2 [get_ports {pci_exp_txp[1]}]
set_property PACKAGE_PIN H1 [get_ports {pci_exp_txn[1]}]
set_property PACKAGE_PIN J4 [get_ports {pci_exp_rxp[1]}]
set_property PACKAGE_PIN J3 [get_ports {pci_exp_rxn[1]}]

set_property PACKAGE_PIN K2 [get_ports {pci_exp_txp[2]}]
set_property PACKAGE_PIN K1 [get_ports {pci_exp_txn[2]}]
set_property PACKAGE_PIN K6 [get_ports {pci_exp_rxp[2]}]
set_property PACKAGE_PIN K5 [get_ports {pci_exp_rxn[2]}]

set_property PACKAGE_PIN M2 [get_ports {pci_exp_txp[3]}]
set_property PACKAGE_PIN M1 [get_ports {pci_exp_txn[3]}]
set_property PACKAGE_PIN L4 [get_ports {pci_exp_rxp[3]}]
set_property PACKAGE_PIN L3 [get_ports {pci_exp_rxn[3]}]

set_property PACKAGE_PIN N4 [get_ports {pci_exp_txp[4]}]
set_property PACKAGE_PIN N3 [get_ports {pci_exp_txn[4]}]
set_property PACKAGE_PIN M6 [get_ports {pci_exp_rxp[4]}]
set_property PACKAGE_PIN M5 [get_ports {pci_exp_rxn[4]}]

set_property PACKAGE_PIN P2 [get_ports {pci_exp_txp[5]}]
set_property PACKAGE_PIN P1 [get_ports {pci_exp_txn[5]}]
set_property PACKAGE_PIN P6 [get_ports {pci_exp_rxp[5]}]
set_property PACKAGE_PIN P5 [get_ports {pci_exp_rxn[5]}]

set_property PACKAGE_PIN T2 [get_ports {pci_exp_txp[6]}]
set_property PACKAGE_PIN T1 [get_ports {pci_exp_txn[6]}]
set_property PACKAGE_PIN R4 [get_ports {pci_exp_rxp[6]}]
set_property PACKAGE_PIN R3 [get_ports {pci_exp_rxn[6]}]

set_property PACKAGE_PIN U4 [get_ports {pci_exp_txp[7]}]
set_property PACKAGE_PIN U3 [get_ports {pci_exp_txn[7]}]
set_property PACKAGE_PIN T6 [get_ports {pci_exp_rxp[7]}]
set_property PACKAGE_PIN T5 [get_ports {pci_exp_rxn[7]}]

# PERST#
set_property PACKAGE_PIN Y26 [get_ports {sys_rst_n}]
set_property PULLUP true [get_ports {sys_rst_n}]
set_property IOSTANDARD LVCMOS18 [get_ports {sys_rst_n}]

# 50 MHz on-board oscillator
set_property PACKAGE_PIN AA28 [get_ports {clk_50}]
set_property IOSTANDARD LVCMOS18 [get_ports {clk_50}]

# Status LEDs
set_property PACKAGE_PIN P30 [get_ports {led[0]}]
set_property PACKAGE_PIN M30 [get_ports {led[1]}]
set_property PACKAGE_PIN N30 [get_ports {led[2]}]
set_property IOSTANDARD LVCMOS18 [get_ports {led[0]}]
set_property IOSTANDARD LVCMOS18 [get_ports {led[1]}]
set_property IOSTANDARD LVCMOS18 [get_ports {led[2]}]

create_clock -name clk_50 -period 20.000 [get_ports clk_50]
# PCIe Gen2 x8 PIPE / user clock domains (PIPE_PCLK_IN clocks TXUSRCLK/RXUSRCLK and RXCHBONDO->RXCHBONDI)
create_clock -name pcie_pclk -period 4.000 [get_nets pcie_7x_x8_i.PIPE_PCLK_IN]
create_clock -name pcie_userclk2 -period 4.000 [get_nets {user_clk pcie_7x_x8_i.PIPE_USERCLK2_IN}]
create_clock -name pcie_userclk1 -period 2.000 [get_nets pcie_7x_x8_i.PIPE_USERCLK1_IN]
create_clock -name pcie_oobclk -period 4.000 [get_nets pcie_7x_x8_i.PIPE_OOBCLK_IN]
