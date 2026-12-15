#!/usr/bin/env python3
"""
RTX 5070 Ti (Blackwell) Linux NVML 降压锁频一键工具（零第三方依赖）
直接通过 ctypes 调用 NVIDIA 驱动自带的 libnvidia-ml.so.1，无需安装任何挖矿软件或 pip 包。

用法示例（需 root / sudo 权限）：
  sudo python3 gpu_undervolt.py llm      # 本地 LLM 推理推荐档 (+250 MHz / 2550 MHz / 250W)
  sudo python3 gpu_undervolt.py train    # 微调训练稳妥档     (+150 MHz / 2650 MHz / 250W)
  sudo python3 gpu_undervolt.py eco      # 极致静音养卡档     (+400 MHz / 2450 MHz / 250W)
  sudo python3 gpu_undervolt.py custom --offset 300 --max-clock 2500 --pl 250
  sudo python3 gpu_undervolt.py reset    # 一键还原出厂默认 (+0 MHz / 解除锁频 / 300W)
  sudo python3 gpu_undervolt.py status   # 查看所有 GPU 当前偏移、频率、功耗与温度
"""

import argparse
import ctypes
import os
import subprocess
import sys

# 内置预设档位（基于双 RTX 5070 Ti 实测曲线制定）
PRESETS = {
    "llm": {
        "desc": "本地 LLM 推理推荐（兼顾极低功耗、静音与 100% 数值稳定冗余）",
        "offset": 250,
        "min_clock": 300,
        "max_clock": 2550,
        "pl": 250,
    },
    "train": {
        "desc": "模型微调 / 长时训练稳妥档（优先防止 NaN，保留足够电压余量）",
        "offset": 150,
        "min_clock": 300,
        "max_clock": 2650,
        "pl": 250,
    },
    "eco": {
        "desc": "极致静音养卡档（本机 3 轮实测通过：墙上 ~392W / 62℃ / 风扇 39-52%）",
        "offset": 400,
        "min_clock": 300,
        "max_clock": 2450,
        "pl": 250,
    },
}

NVML_SUCCESS = 0
NVML_TEMPERATURE_GPU = 0
NVML_CLOCK_GRAPHICS = 0


class NVML:
    def __init__(self):
        try:
            self.lib = ctypes.CDLL("libnvidia-ml.so.1")
        except OSError as e:
            sys.exit(f"[错误] 无法加载 libnvidia-ml.so.1（请确认已安装 NVIDIA 驱动）: {e}")

        self.lib.nvmlErrorString.restype = ctypes.c_char_p
        self.lib.nvmlErrorString.argtypes = [ctypes.c_int]
        self._check(self.lib.nvmlInit_v2(), "nvmlInit_v2")

    def _check(self, code, fn_name):
        if code != NVML_SUCCESS:
            msg = self.lib.nvmlErrorString(code).decode("utf-8", errors="replace")
            raise RuntimeError(f"{fn_name} 失败 (code={code}): {msg}")

    def shutdown(self):
        self.lib.nvmlShutdown()

    def device_count(self):
        count = ctypes.c_uint(0)
        self._check(self.lib.nvmlDeviceGetCount_v2(ctypes.byref(count)), "nvmlDeviceGetCount_v2")
        return count.value

    def get_handle(self, index):
        handle = ctypes.c_void_p()
        self._check(
            self.lib.nvmlDeviceGetHandleByIndex_v2(ctypes.c_uint(index), ctypes.byref(handle)),
            f"nvmlDeviceGetHandleByIndex_v2({index})",
        )
        return handle

    def get_name(self, handle):
        buf = ctypes.create_string_buffer(96)
        self._check(self.lib.nvmlDeviceGetName(handle, buf, 96), "nvmlDeviceGetName")
        return buf.value.decode("utf-8", errors="replace")

    def set_core_offset(self, handle, offset_mhz):
        self._check(
            self.lib.nvmlDeviceSetGpcClkVfOffset(handle, ctypes.c_int(offset_mhz)),
            f"nvmlDeviceSetGpcClkVfOffset({offset_mhz})",
        )

    def get_core_offset(self, handle):
        val = ctypes.c_int(0)
        code = self.lib.nvmlDeviceGetGpcClkVfOffset(handle, ctypes.byref(val))
        return val.value if code == NVML_SUCCESS else None

    def set_locked_clocks(self, handle, min_mhz, max_mhz):
        self._check(
            self.lib.nvmlDeviceSetGpuLockedClocks(
                handle, ctypes.c_uint(min_mhz), ctypes.c_uint(max_mhz)
            ),
            f"nvmlDeviceSetGpuLockedClocks({min_mhz}, {max_mhz})",
        )

    def reset_locked_clocks(self, handle):
        self._check(
            self.lib.nvmlDeviceResetGpuLockedClocks(handle),
            "nvmlDeviceResetGpuLockedClocks",
        )

    def set_power_limit(self, handle, watts):
        self._check(
            self.lib.nvmlDeviceSetPowerManagementLimit(handle, ctypes.c_uint(int(watts * 1000))),
            f"nvmlDeviceSetPowerManagementLimit({watts}W)",
        )

    def get_default_power_limit(self, handle):
        mw = ctypes.c_uint(0)
        self._check(
            self.lib.nvmlDeviceGetPowerManagementDefaultLimit(handle, ctypes.byref(mw)),
            "nvmlDeviceGetPowerManagementDefaultLimit",
        )
        return mw.value / 1000.0

    def get_status(self, handle):
        temp = ctypes.c_uint(0)
        pwr = ctypes.c_uint(0)
        pl = ctypes.c_uint(0)
        clk = ctypes.c_uint(0)
        fan = ctypes.c_uint(0)

        self.lib.nvmlDeviceGetTemperature(handle, NVML_TEMPERATURE_GPU, ctypes.byref(temp))
        self.lib.nvmlDeviceGetPowerUsage(handle, ctypes.byref(pwr))
        self.lib.nvmlDeviceGetPowerManagementLimit(handle, ctypes.byref(pl))
        self.lib.nvmlDeviceGetClockInfo(handle, NVML_CLOCK_GRAPHICS, ctypes.byref(clk))
        fan_ok = self.lib.nvmlDeviceGetFanSpeed(handle, ctypes.byref(fan)) == NVML_SUCCESS

        return {
            "name": self.get_name(handle),
            "offset": self.get_core_offset(handle),
            "clock_mhz": clk.value,
            "power_w": pwr.value / 1000.0,
            "pl_w": pl.value / 1000.0,
            "temp_c": temp.value,
            "fan_pct": fan.value if fan_ok else None,
        }


def require_root():
    if os.geteuid() != 0:
        sys.exit("[错误] 修改 GPU 偏移、锁频与功耗墙需要 root 权限，请使用 sudo python3 ... 运行。")


def enable_persistence_mode():
    subprocess.run(
        ["nvidia-smi", "-pm", "1"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
    )


def print_status(nvml, indices):
    print("GPU | 型号                      | 偏移(MHz) | 当前频率 | 功耗 / 墙       | 温度 | 风扇")
    print("-" * 86)
    for idx in indices:
        h = nvml.get_handle(idx)
        s = nvml.get_status(h)
        off_str = f"{s['offset']:+d}" if s["offset"] is not None else "N/A"
        fan_str = f"{s['fan_pct']}%" if s["fan_pct"] is not None else "N/A"
        print(
            f" {idx:<2d} | {s['name']:<25s} | {off_str:>9s} | {s['clock_mhz']:>4d} MHz | "
            f"{s['power_w']:>5.1f}W / {s['pl_w']:>5.1f}W | {s['temp_c']:>2d}℃ | {fan_str}"
        )


def parse_gpus(gpu_arg, total):
    if not gpu_arg or gpu_arg.lower() == "all":
        return list(range(total))
    indices = [int(x.strip()) for x in gpu_arg.split(",") if x.strip() != ""]
    for idx in indices:
        if idx < 0 or idx >= total:
            sys.exit(f"[错误] 无效的 GPU 编号 {idx}（检测到 {total} 张卡：0..{total - 1}）。")
    return indices


def main():
    parser = argparse.ArgumentParser(
        description="NVIDIA RTX 5070 Ti Linux 原生 NVML 降压锁频脚本（零外部依赖）"
    )
    parser.add_argument(
        "mode",
        choices=["llm", "train", "eco", "custom", "reset", "status"],
        help="选择预设档位 (llm / train / eco)、自定义 (custom)、还原 (reset) 或查看状态 (status)",
    )
    parser.add_argument("--gpus", default="all", help="目标显卡编号，如 'all' 或 '0,1'（默认 all）")
    parser.add_argument("--offset", type=int, help="custom 模式：核心频率偏移 MHz（如 250 / 350 / 400）")
    parser.add_argument("--min-clock", type=int, default=300, help="custom 模式：最低核心频率 MHz（默认 300）")
    parser.add_argument("--max-clock", type=int, help="custom 模式：最高核心频率上限 MHz（如 2450 / 2550）")
    parser.add_argument("--pl", type=int, default=250, help="custom 模式：功耗墙 W（5070 Ti 最低 250W）")

    args = parser.parse_args()
    nvml = NVML()

    try:
        total = nvml.device_count()
        indices = parse_gpus(args.gpus, total)

        if args.mode == "status":
            print_status(nvml, indices)
            return

        require_root()
        enable_persistence_mode()

        if args.mode == "reset":
            print(">>> 正在将所有选定 GPU 还原为出厂默认状态...")
            for idx in indices:
                h = nvml.get_handle(idx)
                nvml.set_core_offset(h, 0)
                nvml.reset_locked_clocks(h)
                default_pl = nvml.get_default_power_limit(h)
                nvml.set_power_limit(h, default_pl)
            print(">>> 还原完成。\n")
            print_status(nvml, indices)
            return

        if args.mode == "custom":
            if args.offset is None or args.max_clock is None:
                sys.exit("[错误] custom 模式必须指定 --offset 和 --max-clock（例如 --offset 300 --max-clock 2500）。")
            cfg = {
                "desc": "自定义降压锁频参数",
                "offset": args.offset,
                "min_clock": args.min_clock,
                "max_clock": args.max_clock,
                "pl": args.pl,
            }
        else:
            cfg = PRESETS[args.mode]

        print(f">>> 应用档位 [{args.mode}]: {cfg['desc']}")
        print(
            f"    参数: Core Offset = {cfg['offset']:+d} MHz | "
            f"Clock Lock = {cfg['min_clock']}..{cfg['max_clock']} MHz | Power Limit = {cfg['pl']} W"
        )
        for idx in indices:
            h = nvml.get_handle(idx)
            nvml.set_power_limit(h, cfg["pl"])
            nvml.set_core_offset(h, cfg["offset"])
            nvml.set_locked_clocks(h, cfg["min_clock"], cfg["max_clock"])

        print(">>> 设置已生效（重启或运行 reset 即恢复出厂默认）：\n")
        print_status(nvml, indices)
    finally:
        nvml.shutdown()


if __name__ == "__main__":
    main()
