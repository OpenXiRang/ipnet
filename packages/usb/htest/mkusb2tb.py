"""usb2 测试台配置生成。"""
import json
import pathlib
import shutil
import sys

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
out.mkdir(parents=True, exist_ok=True)
k = (json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}).get("knobs", {})

shutil.copy2(pathlib.Path(__file__).with_name("Usb2Tb.bsv"), out / "Usb2Tb.bsv")

mode = k.get("mode", "device")
phy = k.get("phy", "fs")
sof = "True" if k.get("sof", True) else "False"
stream = "True" if k.get("stream", False) else "False"
hb = "True" if k.get("hostBridge", False) else "False"
usb3 = "True" if k.get("usb3", False) else "False"
xhci = "True" if k.get("xhci", False) else "False"
ep = int(k.get("endpoints", 4))
fd = int(k.get("fifoDepth", 16))

(out / "Usb2Cfg.bsv").write_text(
    "package Usb2Cfg;\n\n"
    f'String cfgMode = "{mode}";\n'
    f'String cfgPhy = "{phy}";\n'
    f"Bool cfgSof = {sof};\n"
    f"Bool cfgStream = {stream};\n"
    f"Bool cfgHostBridge = {hb};\n"
    f"Bool cfgUsb3 = {usb3};\n"
    f"Bool cfgXhci = {xhci};\n"
    f"typedef {ep} ENDPOINTS;\n"
    f"typedef {fd} FIFO_DEPTH;\n\n"
    "endpackage\n",
    encoding="utf-8",
)
