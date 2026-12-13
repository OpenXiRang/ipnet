<div align="center">

<h1>ipnet</h1>

<a href="https://github.com/OpenXiRang/xrspec"><img alt="spec" src="https://img.shields.io/badge/spec-v2.0.0-4C6A92?style=flat-square"></a>
<img alt="layer" src="https://img.shields.io/badge/layer-L4-2E3440?style=flat-square">
<a href="LICENSE-MIT"><img alt="MIT" src="https://img.shields.io/badge/MIT-5E81AC?style=flat-square"></a>
<a href="LICENSE-APACHE"><img alt="Apache-2.0" src="https://img.shields.io/badge/Apache--2.0-6D8CB5?style=flat-square"></a>
<a href="LICENSE-MULAN"><img alt="MulanPSL-2.0" src="https://img.shields.io/badge/MulanPSL--2.0-8FC6D6?style=flat-square"></a>

<sub>Frame · Route · Link — Ethernet, switches, routers, USB, PCIe, CXL, and SerDes. (9 packages).</sub>

</div>

<hr>

<h3>Packages</h3>

<div align="center">
<table>
<tr><th align="center" valign="middle"><small><small>Package</small></small></th><th align="center" valign="middle"><small><small>Maturity</small></small></th><th align="center" valign="middle"><small><small>Summary</small></small></th></tr>
<tr><td align="center" valign="middle"><small><small><code>cxl</code></small></small></td><td align="center" valign="middle"><small><small><code>simulated</code></small></small></td><td align="center" valign="middle"><small><small>CXL Type-3 HDM decoder, CCI mailbox command engine, LSA storage, and optional event logger.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>erouter</code></small></small></td><td align="center" valign="middle"><small><small><code>simulated</code></small></small></td><td align="center" valign="middle"><small><small>Store-and-forward IPv4 router over RMII ports with RFC 1812 header checks, TTL, incremental checksum and a longest-prefix route table.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>eswitch</code></small></small></td><td align="center" valign="middle"><small><small><code>simulated</code></small></small></td><td align="center" valign="middle"><small><small>Cut through forwarding with a learned address table.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>eth</code></small></small></td><td align="center" valign="middle"><small><small><code>simulated</code></small></small></td><td align="center" valign="middle"><small><small>A buffered 100 Mbps RMII MAC: fill a buffer, write the length, it goes.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>etherbone</code></small></small></td><td align="center" valign="middle"><small><small><code>simulated</code></small></small></td><td align="center" valign="middle"><small><small>Etherbone remote bus probe and CSR record engine with optional White Rabbit TAI/sub-ns timekeeping.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>pcie</code></small></small></td><td align="center" valign="middle"><small><small><code>simulated</code></small></small></td><td align="center" valign="middle"><small><small>PCIe Gen1/Gen2 digital link and transaction layer (LTSSM, 3DW TLP framing, LCRC-32, BAR0 and MSI) over 16-bit PIPE for FPGA GTP/GTH PMA.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>serdes</code></small></small></td><td align="center" valign="middle"><small><small><code>simulated</code></small></small></td><td align="center" valign="middle"><small><small>Parameterized 8b/10b encoder/decoder, K28.5 comma detect, PRBS-7/15 BIST, and RegIf control interface.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>typec</code></small></small></td><td align="center" valign="middle"><small><small><code>simulated</code></small></small></td><td align="center" valign="middle"><small><small>USB Type-C CC attach/orientation detector and USB Power Delivery 4b/5b BMC PHY/MAC controller with CRC-32.</small></small></td></tr>
<tr><td align="center" valign="middle"><small><small><code>usb</code></small></small></td><td align="center" valign="middle"><small><small><code>simulated</code></small></small></td><td align="center" valign="middle"><small><small>Configurable USB 2.0 controller (device/host/otg, FS/ULPI PHY) in BH + BSV.</small></small></td></tr>
</table>
</div>

<h3>Verify</h3>

```console
$ xirang lint <package>
$ xirang test <package>
```

<hr>

<h3>License</h3>

Licensed under [MIT](LICENSE-MIT), [Apache-2.0](LICENSE-APACHE), or [MulanPSL-2.0](LICENSE-MULAN).
