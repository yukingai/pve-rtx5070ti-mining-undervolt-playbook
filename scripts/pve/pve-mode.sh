#!/bin/bash
# ============================================================
# pve-mode.sh — PVE 宿主机一键模式切换脚本
# 平台：Proxmox VE + 华硕 AM5 主板 (Super I/O: nct6799) + Ryzen 9 9950X
#
# 用法（PVE 网页端 节点 -> Shell 中执行）:
#   ./pve-mode.sh mining [60|80|100]   # 挖矿模式: CPU 省电 + 卸载 WiFi/蓝牙 + 排风调速
#   ./pve-mode.sh normal               # 恢复 AI 开发模式: CPU 满血 + BIOS 自动温控
#   ./pve-mode.sh status               # 查看 CPU/风扇/GPU 直通当前状态
#
# 必须以 root 运行。重启 PVE 后所有设置自动恢复默认。
# ============================================================
set -u

# ---------- 防御性定位 nct6799 的 hwmon 路径 ----------
# 踩坑记录: PVE 重启后若 nct6775 模块未加载, grep -l 找不到任何 name 文件,
# dirname 会返回空串, 后续 "$HWMON/pwm2" 拼成 "/pwm2" 导致在 /root 下创建空文件。
HWMON=""
for f in /sys/class/hwmon/hwmon*/name; do
    if [ -r "$f" ] && grep -q "nct6799" "$f" 2>/dev/null; then
        HWMON=$(dirname "$f")
        break
    fi
done

hwmon_ready() {
    # 未加载模块则先尝试加载; 加载后仍找不到则报错退出, 绝不带空路径继续
    if [ -z "$HWMON" ]; then
        modprobe nct6775 2>/dev/null || true
        for f in /sys/class/hwmon/hwmon*/name; do
            if [ -r "$f" ] && grep -q "nct6799" "$f" 2>/dev/null; then
                HWMON=$(dirname "$f")
                break
            fi
        done
    fi
    if [ -z "$HWMON" ]; then
        echo "[错误] 未找到 nct6799 传感器 (nct6775 模块加载失败?), 风扇控制跳过。"
        return 1
    fi
    echo "hwmon 路径: $HWMON"
    return 0
}

set_pwm() {
    # $1 = PWM 占空比 0-255, 其余机箱风扇保持 BIOS 自动 (mode 5)
    local pct="$1"
    if hwmon_ready; then
        # pwm2 实测联动 Fan2 + Fan5 = 机箱排风口
        echo 1 > "$HWMON/pwm2_enable"
        echo "$pct" > "$HWMON/pwm2"
        echo ">>> 排风口 pwm2 已设为 $pct/255 (Fan2 + Fan5)"
    fi
}

cpu_powersave() {
    echo powersave | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null
    if [ -f /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference ]; then
        echo balance_power | tee /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference >/dev/null
    fi
    echo 0 > /sys/devices/system/cpu/cpufreq/boost 2>/dev/null || true
    echo ">>> CPU 已切至 powersave + balance_power + 关闭 boost (9950X 封装功耗 ~46W -> ~26-30W)"
}

cpu_performance() {
    echo 1 > /sys/devices/system/cpu/cpufreq/boost 2>/dev/null || true
    echo performance | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null
    if [ -f /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference ]; then
        echo performance | tee /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference >/dev/null
    fi
    echo ">>> CPU 已恢复 performance + boost 满血模式"
}

unload_wireless() {
    # 逐模块卸载 MT7922 WiFi 及其依赖的蓝牙栈 (修复版: 按依赖顺序卸载, 均容忍失败)
    echo ">>> 正在卸载板载 MediaTek MT7922 WiFi / 蓝牙 ..."
    for m in btusb btrtl btbcm btintel bluetooth mt7921e mt792x_pci mt76x02 mt76; do
        if lsmod | grep -q "^${m} "; then
            modprobe -r "$m" 2>/dev/null \
                && echo "    已卸载 $m" \
                || echo "    跳过 $m (占用中或不存在)"
        fi
    done
    echo ">>> WiFi/蓝牙 卸载完成 (有线路由环境无影响, 省电降噪)"
}

case "${1:-}" in
    mining)
        [ "$(id -u)" -eq 0 ] || { echo "请用 root 运行"; exit 1; }
        case "${2:-80}" in
            60)  PWM=153 ;;
            80)  PWM=204 ;;
            100) PWM=255 ;;
            *)   echo "用法: $0 mining [60|80|100]"; exit 1 ;;
        esac
        cpu_powersave
        unload_wireless
        set_pwm "$PWM"
        echo ">>> 挖矿模式就绪 [排风 ${2:-80}%]"
        ;;
    normal)
        [ "$(id -u)" -eq 0 ] || { echo "请用 root 运行"; exit 1; }
        cpu_performance
        if hwmon_ready; then
            for i in 1 2 3 4 5 7; do
                [ -e "$HWMON/pwm${i}_enable" ] && echo 5 > "$HWMON/pwm${i}_enable" 2>/dev/null || true
            done
            echo ">>> 风扇已恢复 BIOS Smart Fan 自动温控 (mode 5)"
        fi
        echo ">>> AI 开发模式就绪 (WiFi 需重启或 modprobe mt7921e 恢复)"
        ;;
    status)
        echo "=== CPU ==="
        echo "governor: $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null)"
        echo "boost:    $(cat /sys/devices/system/cpu/cpufreq/boost 2>/dev/null || echo N/A)"
        echo "=== 风扇 (nct6799) ==="
        if hwmon_ready; then
            for i in 1 2 3 4 5 7; do
                printf "Fan%s: %4s RPM | PWM: %3s | Mode: %s\n" "$i" \
                    "$(cat "$HWMON/fan${i}_input" 2>/dev/null || echo -)" \
                    "$(cat "$HWMON/pwm${i}" 2>/dev/null || echo -)" \
                    "$(cat "$HWMON/pwm${i}_enable" 2>/dev/null || echo -)"
            done
        fi
        echo "=== GPU 直通 ==="
        lspci -nn | grep -i "10de:2c05" || echo "未见 10de:2c05 (RTX 5070 Ti)"
        ;;
    *)
        echo "用法: $0 mining [60|80|100] | normal | status"
        exit 1
        ;;
esac
