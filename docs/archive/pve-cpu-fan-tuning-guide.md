# PVE 宿主机 CPU 省电调速与机箱风扇控温手册

> **适用主机**：Proxmox VE（PVE）宿主机 + 华硕（ASUS）AM5 主板（Super I/O：`nct6799`）+ AMD Ryzen 9 9950X + 双 RTX 5070 Ti  
> **核心目的**：在双显卡满载挖矿（或 GPU 推理）而 CPU 空载的场景下，**无需进 BIOS**，直接在 PVE Shell 中降低 CPU 空载功耗发热、手动拉高机箱风道转速，且随时可一键恢复 BIOS/满血默认状态。

---

## 一、PVE 宿主机：CPU 省电调速（9950X）

PVE 默认使用 `performance` 调速器，会导致 9950X 空载时依然频繁将核心睿频拉到 5.5–5.6 GHz（待机功耗 ~46W）。显卡挖矿仅占用极少 CPU，切到省电模式**完全不影响双卡算力**。

### 1. 一键切换省电模式（推荐挖矿期间使用）
在 PVE 网页端 **节点 → Shell** 中执行（无需重启，立刻生效）：

```bash
# 1) 切换所有核心为 powersave 调速器
echo powersave | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null

# 2) 若启用了 amd-pstate-epp，将能效偏好设为 balance_power（更省电可改 power）
if [ -f /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference ]; then
  echo balance_power | tee /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference >/dev/null
fi

# 3) （可选）关闭 CPU 睿频 Boost，彻底不冲 5.5 GHz
echo 0 > /sys/devices/system/cpu/cpufreq/boost 2>/dev/null || true
```

> **说明**：9950X 为双 CCD + 独立 I/O Die 架构，I/O Die 存在约 20–25W 待机底噪，切换后整颗 CPU 封装功耗通常会从 ~46W 降至 ~28–35W。

### 2. 一键恢复满血性能（切回 AI 开发时使用）
*(注：直接重启 PVE 也会自动恢复默认。)*

```bash
echo 1 > /sys/devices/system/cpu/cpufreq/boost 2>/dev/null || true
echo performance | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null
if [ -f /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference ]; then
  echo performance | tee /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference >/dev/null
fi
```

---

## 二、PVE 宿主机：机箱风扇查看与手动调速（华硕主板 `nct6799`）

当 CPU 空载、双卡满载时，主板默认按 CPU 温度控制机箱风扇，导致机箱风量不足、显卡积热。通过加载 `nct6775` 内核模块即可在 PVE 中直接接管机箱风扇转速。

### 1. 加载驱动模块（每次重启 PVE 后需执行一次）
```bash
modprobe nct6775
```
*(若希望 PVE 开机自动加载，可执行一次：`echo "nct6775" > /etc/modules-load.d/nct6775.conf`)*

### 2. 查看各风扇接口实时转速与模式
*(以下脚本自动定位 `nct6799` 对应的 `hwmon` 目录，避免重启后 `hwmon8` 编号变化导致路径失效。)*

```bash
HWMON=$(dirname "$(grep -l "nct6799" /sys/class/hwmon/hwmon*/name | head -n 1)")
echo "Using: $HWMON"
for i in 1 2 3 4 5 7; do
  printf "Fan%s: %4s RPM | PWM: %3s | Mode: %s\n" "$i" \
    "$(cat "$HWMON/fan${i}_input" 2>/dev/null || echo -)" \
    "$(cat "$HWMON/pwm${i}" 2>/dev/null || echo -)" \
    "$(cat "$HWMON/pwm${i}_enable" 2>/dev/null || echo -)"
done
```

### 3. 一键拉高机箱风道转速
PWM 数值范围为 `0–255`（`215` ≈ 85% 强风均衡，`255` = 100% 满速）：

- **拉到 85%（推荐，风量大且噪音可控）**：
  ```bash
  HWMON=$(dirname "$(grep -l "nct6799" /sys/class/hwmon/hwmon*/name | head -n 1)")
  for i in 1 2 3 4 7; do
    echo 1 > "$HWMON/pwm${i}_enable"
    echo 215 > "$HWMON/pwm${i}"
  done
  ```
- **拉到 100% 满速（散热最强）**：
  ```bash
  HWMON=$(dirname "$(grep -l "nct6799" /sys/class/hwmon/hwmon*/name | head -n 1)")
  for i in 1 2 3 4 7; do
    echo 1 > "$HWMON/pwm${i}_enable"
    echo 255 > "$HWMON/pwm${i}"
  done
  ```

### 4. 一键恢复 BIOS 自动温控曲线
*(Nuvoton `nct6799` 芯片中，模式 `5` 为主板 Smart Fan 自动温控；重启 PVE 同样会自动恢复。)*

```bash
HWMON=$(dirname "$(grep -l "nct6799" /sys/class/hwmon/hwmon*/name | head -n 1)")
for i in 1 2 3 4 7; do
  echo 5 > "$HWMON/pwm${i}_enable"
done
```

---

## 三、附：Ubuntu 挖矿 VM（`<VM_IP>`）双 5070 Ti 常用命令速查

在 Windows PowerShell 连接挖矿 VM：
```powershell
ssh -i "$env:USERPROFILE\.ssh\<SSH_KEY_NAME>" root@<VM_IP>
```

| 场景 | 命令（在 Ubuntu VM 内执行） | 实测参考效果 |
| :--- | :--- | :--- |
| **安全查看实时挖矿日志** | `tail -f /root/miner/krig.log` | 看完按 `Ctrl + C` 退出，**不影响挖矿** |
| **查看双卡实时温度功耗** | `watch -n 2 nvidia-smi` | 每 2 秒刷新，按 `Ctrl + C` 退出 |
| **切换黄金甜点档（当前默认）** | `nvidia-smi -i 0 -lgc 300,2400 && nvidia-smi -i 1 -lgc 300,2400` | 约 67–69℃ / 351W / 330 TH/s |
| **切换极致凉快省电档** | `nvidia-smi -i 0 -lgc 300,2100 && nvidia-smi -i 1 -lgc 300,2100` | 约 63℃ / 264W / 288 TH/s |
| **取消锁频恢复默认** | `nvidia-smi -i 0 -rgc && nvidia-smi -i 1 -rgc` | 恢复 250W 自由睿频 |
| **彻底停止挖矿** | `tmux kill-session -t mine` | 停止后台 `krig-miner` 进程 |
| **重新启动挖矿** | `tmux new-session -d -s mine '/root/miner/start_prl.sh'` | 后台拉起并自动应用 `2400 MHz` 甜点 |
