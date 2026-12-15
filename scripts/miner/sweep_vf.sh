#!/bin/bash
# ============================================================
# sweep_vf.sh — NVIDIA 显卡等间距 V/F 扫频校准脚本 (可复用)
# 用途: 固定一个 V/F 偏移, 对一组等间距频率档位逐档定时测点,
#       配合插座功率计人工记录墙上功耗, 找出边际能效拐点 (真实算力 / 整机功耗)。
#
# 放在装有 NVIDIA 驱动的 Linux 机器上任意目录, root 运行:
#   sudo bash sweep_vf.sh --offset 400 --clocks 2300,2450,2600,2750 --dur 35 --rounds 3
#
# 踩坑提醒 (热滞后):
#   从高频档直接跳回低频档时, 硅体余温 (热漏电) + 风扇惯性会多耗 10-14W,
#   每档结束后脚本会静置 cooldown 秒; 定型档位请再静置 3-5 分钟取稳态值。
# ============================================================
set -u

OFFSET=400          # V/F 偏移 MHz
CLOCKS="2300,2450,2600,2750"
DUR=35              # 每档测试时长 (秒)
ROUNDS=3            # 每档轮数
COOLDOWN=120        # 换档间静置秒数
MIN_CLOCK=300

while [ $# -gt 0 ]; do
    case "$1" in
        --offset)   OFFSET="$2"; shift 2 ;;
        --clocks)   CLOCKS="$2"; shift 2 ;;
        --dur)      DUR="$2"; shift 2 ;;
        --rounds)   ROUNDS="$2"; shift 2 ;;
        --cooldown) COOLDOWN="$2"; shift 2 ;;
        --min-clock) MIN_CLOCK="$2"; shift 2 ;;
        *) echo "未知参数 $1"; exit 1 ;;
    esac
done

[ "$(id -u)" -eq 0 ] || { echo "请用 sudo/root 运行"; exit 1; }

N_GPU=$(nvidia-smi --list-gpus | wc -l)
[ "$N_GPU" -ge 1 ] || { echo "未检测到 NVIDIA GPU"; exit 1; }

echo "=== 扫频校准开始: offset=+$OFFSET MHz, 档位=$CLOCKS, 每档 ${DUR}s x ${ROUNDS} 轮 ==="
nvidia-smi -q -d POWER | grep -E "Power Limit" | head -4
echo "(请同步用插座功率计记录每档墙上功耗, 用于计算真实整机能效)"

nvidia-smi -pm 1 >/dev/null
for i in $(seq 0 $((N_GPU - 1))); do
    nvidia-smi -i "$i" -pl 250 2>/dev/null || echo "  GPU$i: -pl 250 不被支持, 检查 vBIOS 最低功耗墙"
    nvidia-smi -i "$i" --lock-gpu-clocks="$OFFSET" >/dev/null 2>&1 || true
    # 应用 V/F 偏移 (等效 NVML GpcClkVfOffset)
    nvidia-smi -i "$i" -lgc "$MIN_CLOCK,$(echo $CLOCKS | cut -d, -f1)" >/dev/null
done
# 设置偏移
nvidia-smi --gpc-clk-vf-offset="$OFFSET" 2>/dev/null || \
    for i in $(seq 0 $((N_GPU - 1))); do nvidia-smi -i "$i" --gpc-clk-vf-offset="$OFFSET" >/dev/null; done

IFS=',' read -ra CLK_ARR <<< "$CLOCKS"
for CLK in "${CLK_ARR[@]}"; do
    echo ""
    echo "---- 档位 ${CLK} MHz (offset +$OFFSET) ----"
    for r in $(seq 1 "$ROUNDS"); do
        for i in $(seq 0 $((N_GPU - 1))); do
            nvidia-smi -i "$i" -lgc "$MIN_CLOCK,$CLK" >/dev/null
        done
        echo "[轮 $r] 跑 ${DUR}s ..."
        sleep "$DUR"
        nvidia-smi \
            --query-gpu=index,clocks.gr,power.draw,temperature.gpu,fan.speed,utilization.gpu \
            --format=csv,noheader
        echo "  >>> 请记录此刻插座功率计读数"
    done
    echo "静置 ${COOLDOWN}s 消除热滞后..."
    sleep "$COOLDOWN"
done

echo ""
echo "=== 扫频完成, 恢复默认 (解除锁频 + 偏移归零) ==="
for i in $(seq 0 $((N_GPU - 1))); do
    nvidia-smi -i "$i" -rgc >/dev/null
    nvidia-smi -i "$i" --gpc-clk-vf-offset=0 >/dev/null 2>&1 || true
done
nvidia-smi --query-gpu=index,clocks.gr,power.draw,temperature.gpu --format=csv,noheader
echo "完成。用「各档平均算力 / 各档平均墙上功耗」算能效比, 找边际拐点。"
