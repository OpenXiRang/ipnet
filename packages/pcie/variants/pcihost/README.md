# pcihost

PCIe ECAM Root Complex Host Bridge IP (`RegIf` APB4 slave).

## Features

- Synthesizable Type-0 ECAM config space (`0x000..0x3FF`, parameterized `slots`) with `VID/DID`, `CMD/STS`, `BAR0` (1MB align probe mask), `BAR1` (64KB align probe mask), and MSI capability (`0x40..0x48`).
- Out-of-range slots return `0xFFFF_FFFF` (`~0`) matching standard PCIe ECAM behavior.
- Host bridge MSI doorbell catcher (`0x808`, `msi` feature) and INTx routing/injection (`0x810..0x820`).
