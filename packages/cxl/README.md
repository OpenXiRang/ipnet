# cxl

CXL 3.x Type-3 memory device controller IP (`RegIf` APB4 slave).

## Features

- HDM decoder configuration + commit/committed handshake (`HDM0_CTRL` / `HDM0_STS`).
- Primary Mailbox CCI command processor (`0x4000` Identify Memory Device, `0x4200` Get Health Info, `0x4102` Get LSA, `0x4103` Set LSA, `0x0100` Get Event Records, `0x0101` Clear Event Records).
- Parameterized Label Storage Area (`lsaWords`) and optional Event Logs (`events` feature).
