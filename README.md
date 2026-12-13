# ipnet

OpenXiRang `L4` 网络与高速互连外设域工作区，收敛 9 个独立可寻址逻辑包（并保留吸收变体的完整 Git 历史；`RmiiTx`/`RmiiRx` 已下沉至 `L2 xrphy` 消除同层依赖）：

- `eth`：以太网 MAC 控制器（以 `emac` 为主干，含 1588 PTP 与 BD-DMA，吸收 `e1000`、`eth10g` 变体历史）
- `eswitch`：多端口二层以太网交换引擎
- `erouter`：三层 IPv4 路由转发引擎
- `etherbone`：Etherbone 以太网总线桥接控制器
- `usb`：USB 控制器（以 `usb2` 为主干，吸收 `usb3`、`xhci` 变体历史）
- `typec`：USB Type-C PD 4b/5b 与 BMC 控制器
- `pcie`：PCIe PIPE LTSSM 与 TLP 控制器（吸收 `pcihost` 变体历史）
- `cxl`：Compute Express Link 控制器
- `serdes`：高速串行收发器控制器（吸收 `pcs` 变体历史）
