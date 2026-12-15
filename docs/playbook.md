[English](./playbook.en.md) | **简体中文**

# PVE + 双 RTX 5070 Ti 挖矿服务器搭建、调优与变现全流程手册

> **适用平台**：Proxmox VE 宿主机 + 华硕 AM5 主板（Super I/O `nct6799`，板载 MediaTek MT7922 WiFi `mt7921e`）+ AMD Ryzen 9 9950X + 64GB DDR5
> **矿机**：Ubuntu 24.04.3 LTS VM（`<VM_HOSTNAME>`，示例 IP `<VM_IP>`，内核 `6.8.0-155-generic`，Secure Boot 关闭）+ PCIe 直通 2× RTX 5070 Ti（`01:00.0` / `03:00.0`，设备 ID `10de:2c05`）
> **驱动**：`nvidia-driver-620-server-open`（`620.70.06`）+ 预编译模块 `linux-modules-nvidia-620-server-open-generic`
> **最终成绩（11+ 小时盖侧板验收）**：`1489 accepted / 0 rejected`，双卡 66.2℃ / 65.8℃，风扇 59% / 58%，单卡 147.9W / 149.1W，双卡算力 **334.64 TH/s**，插座稳态 **392W**，整机能效 **`0.853 TH/W`**（较出厂默认 648W / 0.58 TH/W 提升 **+47%**）
>
> 本文所有敏感信息使用占位符：`<YOUR_KRYPTEX_USERNAME>`、`<VM_IP>`、`<SSH_KEY_PATH>`。请逐条替换后执行。

---

## 目录

1. [架构方案：PVE 虚拟化隔离](#一架构方案pve-虚拟化隔离)
2. [PVE 宿主机调优（pve-mode.sh）](#二pve-宿主机调优)
3. [矿池与钱包注册（Kryptex）](#三矿池与钱包注册kryptex)
4. [Ubuntu VM 环境搭建](#四ubuntu-vm-环境搭建)
5. [下载 krig-miner 与启动脚本](#五下载-krig-miner-与启动脚本)
6. [systemd 开机自启](#六systemd-开机自启)
7. [降压锁频调优（+400 MHz / 2450 MHz / 250W）](#七降压锁频调优)
8. [11+ 小时稳定性验收数据](#八11-小时稳定性验收数据)
9. [变现：礼品卡消费（零冻卡风险）](#九变现礼品卡消费零冻卡风险)
10. [九大踩坑与难点复盘](#十九大踩坑与难点复盘)
11. [测试结束：干净切回 AI 开发](#十一测试结束干净切回-ai-开发)
12. [附带脚本清单与使用说明](#十二附带脚本清单与使用说明)

---

## 一、架构方案：PVE 虚拟化隔离

**核心原则：绝不在 PVE 宿主机直接装挖矿软件。** 挖矿软件是闭源二进制文件，放在独立 VM 中隔离，测完直接销毁，对 AI 开发环境零影响。

新建 VM `<VM_HOSTNAME>`：4–8 vCPU、8–16GB 内存、30GB 硬盘，测试期间把双卡 PCIe 直通给它（原 AI VM 停机）。

### PVE 双卡直通核对清单（已配好可跳过）

1. 主板 BIOS 开启 **SVM** 与 **IOMMU**。
2. PVE `/etc/default/grub` 中 `GRUB_CMDLINE_LINUX_DEFAULT` 包含（AMD 平台）：
   ```
   amd_iommu=on iommu=pt
   ```
   改完执行 `update-grub` 并重启。
3. 显卡被 `vfio-pci` 接管（宿主机不加载 `nvidia` / `nouveau`）。验证：
   ```bash
   lspci -nnk -s 01:00.0 ; lspci -nnk -s 03:00.0
   # Kernel driver in use: vfio-pci
   ```
4. 测试 VM 硬件配置：
   - 机型（Machine）：`q35`
   - BIOS：`OVMF (UEFI)`（Secure Boot 关闭）
   - CPU 类型：`host`
   - PCI 设备：两张 RTX 5070 Ti（`01:00.0`、`03:00.0`），勾选 `All Functions`、`ROM-Bar`、`PCI-Express`

---

## 二、PVE 宿主机调优

一键脚本 `pve-mode.sh` 已封装以下全部操作（见[附带脚本清单](#十二附带脚本清单与使用说明)），这里给出等价手动命令。

### 1. CPU 省电（挖矿期间）

PVE 默认 `performance` 调速器会让空载 9950X 频繁睿频 5.5 GHz（待机 ~46W）。GPU 挖矿几乎不占 CPU，切省电不影响算力：

```bash
echo powersave | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null
if [ -f /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference ]; then
  echo balance_power | tee /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference >/dev/null
fi
echo 0 > /sys/devices/system/cpu/cpufreq/boost 2>/dev/null || true
```

> 9950X 双 CCD + 独立 I/O Die 存在约 20–25W 底噪，切换后 CPU 封装功耗降至 **~26–30W**。

### 2. 卸载闲置 WiFi / 蓝牙

```bash
for m in btusb btrtl btbcm btintel bluetooth mt7921e mt792x_pci mt76; do
  lsmod | grep -q "^${m} " && modprobe -r "$m" 2>/dev/null
done
```

### 3. 机箱排风接管（nct6799）

```bash
modprobe nct6775
# 写入开机自动加载（踩坑⑤修复，必须做！）
echo "nct6775" > /etc/modules-load.d/nct6775.conf

# 自动定位 hwmon 目录（勿硬编码 hwmon8，重启后编号会变）
HWMON=$(dirname "$(grep -l "nct6799" /sys/class/hwmon/hwmon*/name | head -n 1)")
echo "Using: $HWMON"

# 查看各风扇
for i in 1 2 3 4 5 7; do
  printf "Fan%s: %4s RPM | PWM: %3s | Mode: %s\n" "$i" \
    "$(cat "$HWMON/fan${i}_input" 2>/dev/null || echo -)" \
    "$(cat "$HWMON/pwm${i}" 2>/dev/null || echo -)" \
    "$(cat "$HWMON/pwm${i}_enable" 2>/dev/null || echo -)"
done

# 排风口 pwm2（联动 Fan2+Fan5）设为 80%（204/255）
echo 1 > "$HWMON/pwm2_enable"
echo 204 > "$HWMON/pwm2"
```

> 踩坑⑥：4-pin PWM 风扇设 `0` 不会停转。快速定位排风口的办法是"反推法"——其余风扇保持 BIOS 自动，逐个把单槽位拉到 100% 满速，听哪个口的风量变化。

### 4. 恢复 AI 开发模式

```bash
echo 1 > /sys/devices/system/cpu/cpufreq/boost 2>/dev/null || true
echo performance | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null
HWMON=$(dirname "$(grep -l "nct6799" /sys/class/hwmon/hwmon*/name | head -n 1)")
for i in 1 2 3 4 5 7; do echo 5 > "$HWMON/pwm${i}_enable" 2>/dev/null; done
# WiFi: modprobe mt7921e 或直接重启宿主机
```

---

## 三、矿池与钱包注册（Kryptex）

### 1. 为什么挖 Pearl (PRL)？

Pearl 的 `pearlhash` 算法（Tensor Core 矩阵乘法密集型负载）是 2026 年**显卡收益第一**的币种，收益约为第二名 Quantus 的 **1.8 倍**。

### 2. 为什么选 Kryptex 矿池？

| 优势 | 说明 |
| :--- | :--- |
| PPS+ 结算 | 费率仅 **3%**，收益稳定不吃运气 |
| 官方 `krig-miner` | **0% 开发者抽水** |
| 中国香港节点 | `stratum+ssl://prl-hk.kryptex.network:8048`，实测延迟 **22–26ms** |
| Auto-convert | 收益自动换算为 BTC / USDT，免去自己卖小币 |
| 低提现门槛 | 满 **1.5 USDT** 或 **0.00001 BTC**（闪电网络）即可提现 |

### 3. 注册避坑（重要！）

- `pool.kryptex.com` 是**矿池前端页面，没有注册按钮**——很多人卡在这一步。
- 注册要去主站：**`https://www.kryptex.com`** 注册账号。
- 注册后点击右上角 **`My Wallets`**，获取 **`Auto-convert username`**，形如 `krxXXXXXXX`。本文后续统一用 `<YOUR_KRYPTEX_USERNAME>` 占位。
- 连接矿池时用户名格式为：`<YOUR_KRYPTEX_USERNAME>.<矿机名>`，如 `krxXXXXXXX.pve-5070ti-x2`。

---

## 四、Ubuntu VM 环境搭建

### 1. SSH 密钥免密登录

在 Windows（管理机）PowerShell：

```powershell
ssh-keygen -t ed25519 -f "$env:USERPROFILE\.ssh\id_ed25519_pve_miner"
type "$env:USERPROFILE\.ssh\id_ed25519_pve_miner.pub" | ssh root@<VM_IP> "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys"
# 以后登录：
ssh -i "$env:USERPROFILE\.ssh\id_ed25519_pve_miner" root@<VM_IP>
```

### 2. 安装驱动（RTX 50 系关键点）

**RTX 5070 Ti 是 Blackwell 架构，必须用 `-server-open` 开源内核模块驱动**（踩坑①），并推荐用 Ubuntu 预编译模块避免 DKMS 编译失败：

```bash
sudo apt update
sudo apt install -y ubuntu-drivers-common tmux curl tar
sudo apt install -y nvidia-driver-620-server-open linux-modules-nvidia-620-server-open-generic
sudo reboot
```

重启后验证双卡识别：

```bash
nvidia-smi
# 应显示两张 NVIDIA GeForce RTX 5070 Ti，Driver Version: 620.70.06
lspci | grep -i nvidia   # 应看到 01:00.0 与 03:00.0
```

---

## 五、下载 krig-miner 与启动脚本

### 1. 下载（避坑④）

**踩坑**：远端直连 GitHub 下载 114MB 矿工包经常卡死，且**不要下错 `arm64` 架构包**（x86 服务器要用 `linux-x64`）。两条路任选：

```bash
mkdir -p /root/miner && cd /root/miner

# 路线 A: GitHub 镜像加速
wget -O krig-miner-1.8.2-linux-x64.tar.gz \
  "https://ghfast.top/https://github.com/kryptex/krig-miner/releases/download/v1.8.2/krig-miner-1.8.2-linux-x64.tar.gz"

# 路线 B: 本机走代理下载后从管理机 scp 上传
# scp krig-miner-1.8.2-linux-x64.tar.gz root@<VM_IP>:/root/miner/

tar -xzf krig-miner-1.8.2-linux-x64.tar.gz
chmod +x krig-miner
./krig-miner --version   # 确认 v1.8.2 且能运行
```

> 踩坑③：`lolMiner` / `Rigel` **不支持 `pearlhash`** 算法，必须用 `krig-miner`（0% 抽水）或 `SRBMiner-MULTI`。

### 2. 启动脚本 `/root/miner/start_prl.sh`

完整内容见 [scripts/miner/start_prl.sh](../scripts/miner/start_prl.sh)。核心参数：

```bash
./krig-miner \
  --url "stratum+ssl://prl-hk.kryptex.network:8048" \
  --url-failover "stratum+ssl://prl-sg.kryptex.network:8048" \
  --url-failover "stratum+ssl://prl.kryptex.network:8048" \
  --user "<YOUR_KRYPTEX_USERNAME>.pve-5070ti-x2" \
  --gpu-plimit 250 \
  --gpu-coffset 400 \
  --gpu-cclock 2450 \
  --api-port 12000 \
  --no-tui \
  --log-file /root/miner/krig.log
```

- **HK / SG / Global 三节点容灾**：香港主节点（22–26ms）优先，新加坡、全球备胎。
- `--gpu-plimit 250`：功耗墙 250W（vBIOS 最低值，见踩坑②）。
- `--gpu-coffset 400` / `--gpu-cclock 2450`：+400 MHz 偏移降压 + 锁 2450 MHz 上限（黄金甜点，详见第七节）。
- `--no-tui`：无界面后台运行（systemd 必需）。
- `--api-port 12000`：本地 API 便于监控。

部署：

```bash
chmod +x /root/miner/start_prl.sh
# 手动改脚本里的 <YOUR_KRYPTEX_USERNAME> 后试跑一次:
/root/miner/start_prl.sh   # 看到 Connected to pool + Accepted share 即成功, Ctrl+C 退出
tail -f /root/miner/krig.log
```

---

## 六、systemd 开机自启

完整模板见 [systemd/krig-miner.service](../systemd/krig-miner.service)：

```ini
[Unit]
Description=Krig Miner - Kryptex Pearl (PRL) miner
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=/bin/sleep 5
ExecStart=/root/miner/start_prl.sh
WorkingDirectory=/root/miner
Restart=on-failure
RestartSec=15
User=root

[Install]
WantedBy=multi-user.target
```

部署与管理：

```bash
cp krig-miner.service /etc/systemd/system/krig-miner.service
systemctl daemon-reload
systemctl enable --now krig-miner

# 常用管理命令
systemctl status krig-miner        # 看运行状态
systemctl restart krig-miner       # 重启（踩坑⑧: 断网切错节点后用它切回香港主节点）
journalctl -u krig-miner -f        # 看服务日志
tail -f /root/miner/krig.log       # 看矿工日志
curl -s http://127.0.0.1:12000     # API 状态（如启用）
systemctl stop krig-miner          # 停止挖矿
```

---

## 七、降压锁频调优

### 1. 硬件底线（踩坑②）

实测 `nvidia-smi -q -d POWER` 确认：5070 Ti vBIOS **最低功耗墙硬性锁在 250W**，`nvidia-smi -pl 200` 会直接报错。因此**无法靠压功耗墙省电**，必须用「正偏移 + 锁最高频」实现降压。

### 2. 原理（二者缺一不可）

- **`--gpu-coffset 400`（V/F 曲线上移 +400 MHz）**：让芯片在更低电压点跑出目标频率 → 省电、降温。
- **`--gpu-cclock 2450`（锁频率上限）**：阻止它沿抬高后的曲线冲上 3100+ MHz 高压不稳定区 → 稳定、不撞墙、不掉驱动。
- 只加偏移不锁频：功耗反弹回 250W 并在高频段瞬间崩溃。

### 3. 扫频实测数据（三轮功率计校准）

固定 `+400 MHz`，每档 35 秒 × 3 轮：

| 档位 | 3 轮墙上读数 | 稳态整机能效比 |
| :--- | :--- | :---: |
| `2300 MHz` | 368 / 382 / 379W | ~0.855 TH/W |
| **`2450 MHz`（定型 🏆）** | 396 / 402 / 399W（稳态 392W） | **0.853 TH/W** |
| `2600 MHz` | 439 / 438 / 440W | 0.810 TH/W |
| `2750 MHz` | 505 / 503 / 499W | 0.753 TH/W |

`2450 → 2600` 需多付 **+47W（+12% 整机）**，仅换 **+21.3 TH/s（+6.4% 算力）**，边际能效跌至 0.453 TH/W，故定型 2450。可复用 [scripts/miner/sweep_vf.sh](../scripts/miner/sweep_vf.sh) 给新显卡做同样的扫频校准。

### 4. 各场景档位总表（`gpu_undervolt.py` 预设）

| 场景 | 偏移 | 锁频 | 功耗墙 | 整机功耗 | 特点 |
| :--- | :---: | :---: | :---: | :---: | :--- |
| 挖矿 / 静音养卡 (`eco`) | +400 | 2450 | 250W | 392W | 能效 0.853 TH/W |
| LLM 推理 (`llm`) | +250 | 2550 | 250W | ~430W | 吐字速度无损，+150MHz 冗余 |
| 微调训练 (`train`) | +150 | 2650 | 250W | ~470W | 防 NaN，数值 100% 稳定 |
| 出厂默认 (`reset`) | +0 | 不限 (~2767) | 300W | ~648W | 能效仅 0.58 TH/W |

---

## 八、11+ 小时稳定性验收数据

**条件**：盖上机箱侧板 + PVE `pwm2` 排风 80% + `2450 MHz (+400)` 连续运行。

| 指标 | 数值 |
| :--- | :--- |
| 有效份额 | **`1489 accepted / 0 rejected`**（零硬件错误、零掉驱动） |
| 双卡温度 | **66.2℃ / 65.8℃** |
| 双卡风扇 | **59% / 58%** |
| 单卡功耗 | **147.9W / 149.1W** |
| 双卡算力 | **334.64 TH/s** |
| 插座实测稳态 | **392W** |
| 整机能效比 | **`0.853 TH/W`**（出厂默认 648W / 0.58 TH/W，提升 **+47%**） |

### 日常监控速查

| 场景 | 命令 |
| :--- | :--- |
| 看实时日志 | `tail -f /root/miner/krig.log` |
| 看温度功耗 | `watch -n 2 nvidia-smi` |
| 极致省电档（2100 MHz） | `nvidia-smi -i 0 -lgc 300,2100 && nvidia-smi -i 1 -lgc 300,2100` |
| 恢复默认锁频 | `nvidia-smi -i 0 -rgc && nvidia-smi -i 1 -rgc` |
| 彻底停止 | `systemctl stop krig-miner` |
| 重启挖矿 | `systemctl restart krig-miner` |

---

## 九、变现：礼品卡消费（零冻卡风险）

### 1. 平台

- **Bitrefill**（`https://www.bitrefill.com`）：切地区 **China**。京东 E 卡 50 CNY 起（实测 50 CNY ≈ $7.97 USD），另有话费流量、Steam 卡。
- **Cryptorefills**（`https://www.cryptorefills.com`）：切地区 **中国 / 中文**。京东 E 卡 **¥30 起**（支持 ¥30/50/100/200/1000/2000/5000，实测 ¥30 ≈ 0.00010637 BTC），另有天猫、滴滴、话费等，部分时段支持支付宝充值券。

### 2. 支付建议

- **优先用 Kryptex 提现里的比特币（闪电网络）**：秒到、手续费近零，防止订单超时失效。
- 如用 **USDT BEP20**：Kryptex 固定扣 **0.5 USDT** 手续费，右侧"你收到"净额必须 **≥ 订单精确金额**，否则订单因金额不足失败。
- **每次下单必须用新地址，不可复用**（地址复用易被风控）。

### 3. 风控说明（为什么不走内地银行卡 / 高频 C2C）

内地主力银行卡（含招商银行万事达等）收到加密货币相关资金可能触发反诈风控、账户冻结或 要求说明资金来源；高频 C2C 场外交易容易收到"黑钱"（赃款），导致银行卡被司法冻结。走**礼品卡直接消费**的路径，收款方是正规电商平台，资金链路干净，是零冻卡风险的首选。

---

## 十、九大踩坑与难点复盘

1. **50 系 Blackwell 必须用 `-server-open` 开源内核模块驱动**：闭源驱动/旧版 open 内核模块都无法在 Blackwell 上正常工作；用 Ubuntu 预编译模块 `linux-modules-nvidia-620-server-open-generic` 可避免 DKMS 编译失败。
2. **5070 Ti vBIOS 最低功耗墙 250W**：`nvidia-smi -pl 200` 报错。省电只能靠「正偏移 + 锁最高频」（V/F 曲线平移）实现。
3. **`lolMiner` / `Rigel` 不支持 `pearlhash`**：必须用 `krig-miner`（0% 抽水，推荐）或 `SRBMiner-MULTI`。
4. **GitHub 直连下载 114MB 矿工包卡死 + 勿下错 `arm64`**：x86 服务器要用 `linux-x64` 包；用 `ghfast.top` 镜像，或本机走代理下载后 `scp` 上传。
5. **PVE 重启后 `nct6775` 未自动加载**：脚本 grep 不到 hwmon，`dirname` 返回空串，`echo > "/pwm2"` 会在 `/root` 下建空文件。修复：写入 `/etc/modules-load.d/nct6775.conf` 开机自动加载 + 脚本内加空路径防御（`pve-mode.sh` 已内置）。
6. **4-pin PWM 风扇设 `0` 不会停转**：定位排风口用"其余自动 + 单槽位 100% 满速"反推法，快速锁定 `pwm2`（联动 `Fan2 + Fan5`）。
7. **扫频热漏电 + 风扇滞后**：从高温 `2750 MHz` 直接跳 `2300 MHz` 时，35 秒内硅体余温与未降速的风扇会多耗约 **10–14W**。需每档间静置 3–5 分钟取稳态值。
8. **宽带凌晨 PPPoE 重拨**：外网中断 20 分钟，矿工指数退避（最长退避到 289s）导致 `nvidia-smi` 掉到 0%/9W；重连后可能切到 246ms 全球备用节点导致 `stale` 偏高。`systemctl restart krig-miner` 可切回 23ms 香港主节点。
9. **收益统计误区**：官网 24h 算力均值会被停机时段拉低（断网 20 分钟也计入均值），看收益要看 `Pending` vs `Available`（`Available` 才是可提现部分，需过确认期）。另外**不建议用 9950X 顺带挖门罗币**：同样 ~180W 功耗下日净利仅 ~¥2，反而烤机箱。

---

## 十一、测试结束：干净切回 AI 开发

1. `systemctl disable --now krig-miner` 停止并禁用开机自启。
2. 确认 Kryptex 余额已提现（或放弃零头）。
3. PVE 中关闭并销毁测试 VM（或保留待复用），把双卡挂回 AI 开发 VM。
4. PVE 宿主机执行 `./pve-mode.sh normal`（重启宿主机同样自动恢复）。
5. 显卡断电/重启后功耗墙与偏移自动恢复默认 TDP。

---

## 十二、附带脚本清单与使用说明

所有脚本位于本目录 `scripts\` 下，另有已存在的 AI 开发机降压脚本 [`scripts/gpu/gpu_undervolt.py`](../scripts/gpu/gpu_undervolt.py)。

### 1. `scripts/pve/pve-mode.sh` — PVE 宿主机一键模式切换

- **是什么**：封装第二节的全部宿主机操作（CPU 省电/恢复、WiFi `mt7921e` 与蓝牙 `btusb` 逐模块卸载、`nct6799` 排风控制），含 nct6775 未加载时的防御性路径校验（踩坑⑤修复）。
- **放在哪**：PVE 宿主机 `/root/pve-mode.sh`（`chmod +x` 后使用）。
- **怎么运行**（PVE 网页端 节点 → Shell，root）：
  ```bash
  /root/pve-mode.sh mining 80    # 挖矿模式，排风 80%（可选 60/80/100）
  /root/pve-mode.sh normal       # 恢复 AI 开发模式
  /root/pve-mode.sh status       # 查看 CPU/风扇/GPU 直通状态
  ```

### 2. `scripts/miner/start_prl.sh` — Ubuntu 挖矿启动脚本

- **是什么**：`krig-miner` 启动封装，含 `<YOUR_KRYPTEX_USERNAME>` 占位、HK/SG/Global 三节点容灾、黄金甜点参数（`+400 MHz` / `2450 MHz` / `250W`）、`--no-tui` 与日志。
- **放在哪**：Ubuntu VM 内 `/root/miner/start_prl.sh`。
- **怎么运行**：先编辑替换 `<YOUR_KRYPTEX_USERNAME>`，`chmod +x` 后由 systemd 拉起（推荐），或手动执行 `/root/miner/start_prl.sh` 试跑。

### 3. `systemd/krig-miner.service` — systemd 开机自启模板

- **是什么**：第六节的服务单元文件（`ExecStartPre=/bin/sleep 5`、`Restart=on-failure`、`RestartSec=15`）。
- **放在哪**：Ubuntu VM 内 `/etc/systemd/system/krig-miner.service`。
- **怎么运行**：`systemctl daemon-reload && systemctl enable --now krig-miner`。

### 4. `scripts/miner/sweep_vf.sh` — 可复用显卡等间距扫频校准脚本

- **是什么**：固定一个 V/F 偏移，对等间距频率档位逐档定时测点并打印温度/功耗/风扇，配合插座功率计人工记录，找边际能效拐点（踩坑⑦已内置 cooldown 静置）。
- **放在哪**：任意装有 NVIDIA 驱动的 Linux 机器。
- **怎么运行**（root）：
  ```bash
  sudo bash sweep_vf.sh --offset 400 --clocks 2300,2450,2600,2750 --dur 35 --rounds 3
  ```

### 5. `scripts/gpu/gpu_undervolt.py` — AI 开发机降压脚本

- **是什么**：零第三方依赖的 NVML 降压锁频工具，含 `llm / train / eco / custom / reset / status` 档位。
- **放在哪**：Ubuntu AI 开发 VM 内如 `/usr/local/bin/gpu_undervolt.py`。
- **怎么运行**（root）：
  ```bash
  sudo python3 gpu_undervolt.py eco      # 挖矿/静音档 +400/2450
  sudo python3 gpu_undervolt.py llm      # 推理档 +250/2550
  sudo python3 gpu_undervolt.py status   # 查看当前状态
  sudo python3 gpu_undervolt.py reset    # 恢复出厂默认
  ```

---

*手册完 · 2026-12-15 · 基于 5 阶段实测与 11+ 小时长时验收数据*
