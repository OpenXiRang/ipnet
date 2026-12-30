<div align="center">

<h1>ipnet</h1>

<a href="https://github.com/OpenXiRang/xrspec"><img alt="spec" src="https://img.shields.io/badge/spec-v2.0.0-4C6A92?style=flat-square"></a>
<img alt="layer" src="https://img.shields.io/badge/layer-L4-2E3440?style=flat-square">
<a href="LICENSE-MIT"><img alt="MIT" src="https://img.shields.io/badge/MIT-5E81AC?style=flat-square"></a>
<a href="LICENSE-APACHE"><img alt="Apache-2.0" src="https://img.shields.io/badge/Apache--2.0-6D8CB5?style=flat-square"></a>
<a href="LICENSE-MULAN"><img alt="MulanPSL-2.0" src="https://img.shields.io/badge/MulanPSL--2.0-8FC6D6?style=flat-square"></a>

<sub>Frame · Route · Link — Ethernet, switches, routers, USB, PCIe, CXL, SerDes, and BLE 5.4. (10 packages).</sub>

</div>

<hr>

<h3>Packages</h3>

<div align="center">
<table>
<tr><th align="center" valign="middle"><small><small>Package</small></small></th><th align="center" valign="middle"><small><small>Maturity</small></small></th><th align="center" valign="middle"><small><small>Summary</small></small></th></tr>
<tr><td align="center" valign="middle"><small><small><code>ble</code></small></small></td><td align="center" valign="middle"><small><small><code>formal</code></small></small></td><td align="center" valign="middle"><small><small>BLE 5.4 1M/2M GFSK baseband PHY with access-address check, 7-bit whitening LFSR, 24-bit CRC, and IQ modulator.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>cxl</code></small></small></td><td align="center" valign="middle"><small><small><code>formal</code></small></small></td><td align="center" valign="middle"><small><small>CXL Type-3 HDM decoder, CCI mailbox command engine, LSA storage, event logger, and optional Host MemRd/MemWr requester.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>erouter</code></small></small></td><td align="center" valign="middle"><small><small><code>formal</code></small></small></td><td align="center" valign="middle"><small><small>Store-and-forward IPv4 router over RMII ports with RFC 1812 header checks, TTL, incremental checksum and a longest-prefix route table.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>eswitch</code></small></small></td><td align="center" valign="middle"><small><small><code>formal</code></small></small></td><td align="center" valign="middle"><small><small>Cut through forwarding with a learned address table.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>eth</code></small></small></td><td align="center" valign="middle"><small><small><code>formal</code></small></small></td><td align="center" valign="middle"><small><small>A buffered 100 Mbps RMII MAC: fill a buffer, write the length, it goes.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>etherbone</code></small></small></td><td align="center" valign="middle"><small><small><code>formal</code></small></small></td><td align="center" valign="middle"><small><small>Etherbone remote bus slave probe and master record generator with optional White Rabbit TAI/sub-ns timekeeping.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>pcie</code></small></small></td><td align="center" valign="middle"><small><small><code>formal</code></small></small></td><td align="center" valign="middle"><small><small>PCIe Gen1/Gen2/Gen3 128b/130b PIPE RC/EP controller with 3DW/4DW TLP, LCRC-32, FC credits, Type 0/1 CfgSpace (PM/MSI/PCIe Caps), auto-CplD, DMA, and SymbiYosys FC proof.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>serdes</code></small></small></td><td align="center" valign="middle"><small><small><code>formal</code></small></small></td><td align="center" valign="middle"><small><small>B11 PhyLinkABI SerDes PCS/PMA controller (8b/10b, 64b/66b, 128b/130b, PAM4, CTLE+DFE EQ, PRBS BERT, eye monitor, RegIf).</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>typec</code></small></small></td><td align="center" valign="middle"><small><small><code>formal</code></small></small></td><td align="center" valign="middle"><small><small>USB Type-C CC attach/orientation detector and USB Power Delivery 4b/5b BMC PHY/MAC controller with CRC-32.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>usb</code></small></small></td><td align="center" valign="middle"><small><small><code>formal</code></small></small></td><td align="center" valign="middle"><small><small>USB 2.0 FS/ULPI device/host/OTG with EP0 auto-enumeration, USB 3.x Gen1/Gen2 SuperSpeed PIPE, xHCI 1.2 TRB Ring DMA, and SymbiYosys xHCI proof.</small></small></td></tr>
</table>
</div>

<h3>Verify</h3>

```console
$ ran lint <package>
$ ran test <package>
```

<hr>

<h3>License</h3>

Licensed under [MIT](LICENSE-MIT), [Apache-2.0](LICENSE-APACHE), or [MulanPSL-2.0](LICENSE-MULAN).
