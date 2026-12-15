# PVE + 双 RTX 5070 Ti 挖水晶币（Pearl / PRL）短期测试教程

> **适用环境**：Proxmox VE（PVE）宿主机 + AMD Ryzen 9 9950X + 64GB DDR5 + 双 RTX 5070 Ti  
> **目标**：在不破坏现有 AI 开发环境的前提下，低成本、安全地跑通显卡挖矿全流程（以当前热门的 Pearl / PRL 为例），方便做几天实测，测完可随时一键清理切回 AI 开发。

---

## 一、架构方案：如何不污染你的 AI 开发环境？

既然宿主机是 **PVE**，最干净的做法是利用虚拟化隔离，**千万不要在 PVE 宿主机直接装挖矿软件**：

- **方案 A（最推荐：独立测试 VM）**  
  新建一台轻量 **Ubuntu 24.04 Server** 虚拟机（分配 4–8 vCPU、8–16GB 内存、30GB 硬盘）。测试期间先关闭你原本的 AI 开发 VM，把两张 RTX 5070 Ti 通过 PCIe 直通（Passthrough）挂载到这台挖矿测试 VM 上。  
  - **优点**：完全隔离（挖矿软件为闭源二进制文件，独立 VM 安全性最高），测完几天后直接销毁 VM 即可，对原 AI 环境零影响。
- **方案 B（图省事：在现有 AI VM 中运行）**  
  如果双卡已经直通给现有的 Ubuntu AI 开发机，也可以直接在其内部用 `tmux` 或容器跑，但不建议与敏感代码/密钥混放。

### PVE 双卡直通快速核对（如已配好可跳过）
1. 主板 BIOS 已开启 **SVM** 与 **IOMMU**。
2. PVE 宿主机 `/etc/default/grub` 中内核参数包含 `amd_iommu=on iommu=pt`（AMD 平台）。
3. 显卡已被 `vfio-pci` 接管（宿主机不加载 `nvidia` / `nouveau` 驱动）。
4. 测试 VM 硬件配置：
   - **机型（Machine）**：`q35`
   - **BIOS**：`OVMF (UEFI)`
   - **CPU 类型**：`host`
   - **PCI 设备**：添加两张 RTX 5070 Ti（勾选 `All Functions`、`ROM-Bar`、`PCI-Express`）。

---

## 二、前置准备：钱包与矿池

挖矿只需要两样东西：**收款地址（钱包）** + **矿池地址（Stratum）**。

### 1. 准备 PRL 收款地址（二选一）
- **自托管钱包（推荐）**：前往 Pearl 官方渠道下载 **Pearl Desktop Wallet** 或 **Pearl Hub**，创建钱包后会获得以 `prl1...` 开头的收款地址。**务必离线抄写助记词，不要存网盘或发微信。**
- **交易所充值地址 / 自动兑换池（适合短期测试）**：
  - 如果只测几天不想折腾新钱包，可以直接在支持 PRL 充值的交易所（如 Gate.io 等）获取 PRL 充值地址（注意核对交易所的**最低充值额**，避免小额矿池打款不到账）。
  - 或者直接使用 **Kryptex Pool** 这类支持“挖矿收益自动兑换为 BTC / USDT 提现”的平台，省去自己去小交易所卖币的麻烦。

### 2. 选择矿池
常见支持 Pearl（`pearlhash` 算法）的矿池：
- **Kryptex Pool**：`stratum+ssl://prl.kryptex.network:8048`
- **2Miners**：`stratum+tcp://prl.2miners.com:1818`
- **HeroMiners**：前往 HeroMiners 官网选择延迟最低的亚洲/香港/新加坡节点。

> **提示**：矿池端口偶尔会调整，开挖前请到对应矿池官网的 "How to start / 开始挖矿" 页面核对最新的亚洲节点 Stratum 地址。

---

## 三、Ubuntu 测试机环境配置

登录你的 Ubuntu 挖矿测试 VM，依次执行以下步骤。

### 1. 安装/确认 NVIDIA 驱动（RTX 50 系关键点）
RTX 5070 Ti 属于 Blackwell 架构，**必须使用 NVIDIA 570 及以上版本的开源内核模块驱动（`nvidia-open`）**：

```bash
sudo apt update && sudo apt install -y ubuntu-drivers-common tmux curl tar
# 安装支持 RTX 50 系的最新 open 驱动（如已有驱动可跳过）
sudo apt install -y nvidia-driver-570-open
sudo reboot
```

重启后检查双卡是否正常识别：

```bash
nvidia-smi
```
确认输出中能看到两张 **NVIDIA GeForce RTX 5070 Ti**，且驱动版本正常。

### 2. 降压与锁功耗（开挖前必做！）
Pearl 的 `pearlhash` 算法基于矩阵乘法，满载发热和功耗都不低。为了保护显卡、降低噪音并提升每瓦收益，建议先开启持久模式并将单卡功耗限制在 **200W** 左右：

```bash
# 开启持久模式（防止空闲时重置功耗设置）
sudo nvidia-smi -pm 1

# 将两张卡（GPU 0 和 GPU 1）的功耗墙限制为 200W
sudo nvidia-smi -i 0 -pl 200
sudo nvidia-smi -i 1 -pl 200

# 验证功耗墙是否生效
nvidia-smi --query-gpu=index,name,power.limit,temperature.gpu --format=csv
```

> **提示**：200W 是一个兼顾能效比和温度的甜点值。如果你机箱风道极好且电费很便宜，后续可微调到 220W–240W 对比算力变化；如果上面那张卡温度超过 75℃，则建议降到 180W。

---

## 四、下载并运行挖矿软件

> **避坑提醒**：传统的 `lolMiner`、`Rigel` 等老牌软件**不支持** `pearlhash` 算法。Linux 下挖 PRL 推荐使用 **SRBMiner-MULTI** 或 **Krig Miner**。

下面以通用性最好的 **SRBMiner-MULTI** 为例：

### 1. 下载软件
前往 GitHub 官方发布页（`doktor83/SRBMiner-Multi`）查看最新 Linux 版本链接并下载解压：

```bash
mkdir -p ~/miner && cd ~/miner
# 请将下方版本号替换为 GitHub Releases 中的最新 Linux 版本
wget https://github.com/doktor83/SRBMiner-Multi/releases/latest/download/SRBMiner-Multi-latest-Linux.tar.gz
tar -xzf SRBMiner-Multi-*.tar.gz
cd SRBMiner-Multi-*
```
*(注：如果 GitHub 下载 `latest` 链接名称带具体版本号，请先在浏览器打开 `https://github.com/doktor83/SRBMiner-Multi/releases` 复制对应 `Linux.tar.gz` 的直链。)*

### 2. 编写启动脚本
创建启动脚本 `start_prl.sh`：

```bash
cat << 'EOF' > start_prl.sh
#!/bin/bash

# === 请替换为你自己的配置 ===
POOL="stratum+tcp://prl.2miners.com:1818"   # 矿池地址（也可换为 Kryptex 或 HeroMiners）
WALLET="YOUR_PRL_WALLET_ADDRESS"            # 替换为你的 prl1... 钱包地址
WORKER="pve-5070ti-x2"                      # 矿机名称（自定义，便于在矿池网页区分）

./SRBMiner-MULTI \
  --disable-cpu \
  --algorithm pearlhash \
  --pool "$POOL" \
  --wallet "$WALLET" \
  --worker "$WORKER" \
  --gpu-boost 3
EOF

chmod +x start_prl.sh
```

> 如果使用 **Krig Miner** 连接 Kryptex 矿池，命令格式通常类似：  
> `./krig-miner --url stratum+ssl://prl.kryptex.network:8048 --user YOUR_WALLET.pve-5070ti-x2`

### 3. 在 `tmux` 后台启动（防止 SSH 断开后停止）

```bash
tmux new -s mine
./start_prl.sh
```

看到日志中陆续出现：
- 识别到两张 RTX 5070 Ti
- `Connected to pool...`
- `Accepted share`（被矿池接受的有效份额）

即代表挖矿成功跑通！按 **`Ctrl + B` 然后松开再按 `D`** 即可将 `tmux` 切到后台保持运行。  
以后想回去看挖矿日志，执行 `tmux attach -t mine` 即可。

---

## 五、运行监控与日常排查

### 1. 实时监控显卡状态
新开一个终端窗口运行：

```bash
watch -n 2 nvidia-smi
```

重点关注以下安全指标：
| 指标 | 建议安全范围 | 异常处理 |
| :--- | :--- | :--- |
| **核心温度（Temp）** | ≤ 70℃（尽量不超过 75℃） | 降低 `-pl` 功耗墙、拆机箱侧板、拉高风扇转速 |
| **单卡功耗（Pwr）** | 180W – 220W | 确认 `nvidia-smi -pl 200` 已生效 |
| **双卡温差** | ≤ 10℃ | 若靠近主板/上方的卡温度明显偏高，说明两卡间距太密吃尾气，建议加装辅助风扇或降低该卡功耗墙 |

### 2. 在矿池网页查看收益
- 稳定跑 **15–30 分钟** 后，打开你所用矿池的官网。
- 在搜索框粘贴你的 `WALLET` 地址，即可查看：
  - **实时算力 / 24 小时平均算力**（单张 5070 Ti 正常约 170–180 Th/s，双卡约 340–360 Th/s，具体以软件和算法版本为准）
  - **无效/拒绝份额（Rejected / Stale Shares）**：正常应低于 **1%–2%**；如果偏高，说明网络延迟大，需更换更近的亚洲节点或检查代理配置。
  - **预计日产币量与起付门槛（Minimum Payout）**。

---

## 六、（可选）顺手测试 9950X 挖门罗币（XMR）

你的 CPU 是 **AMD Ryzen 9 9950X（16 核 32 线程，64MB L3 缓存）**，属于消费级 CPU 中挖 **Monero（XMR，RandomX 算法）** 性能极强的一档。

如果你想顺带体验 CPU 挖矿：
- 建议在另一个 VM（或当前 VM）里使用 **XMRig**，但**务必为 PVE 宿主机和 GPU 调度保留至少 4 个线程**（例如只分配 24–28 线程给 XMRig），否则会拖慢双卡出块提交速度，得不偿失。
- 注意 9950X 满载功耗约 170W–200W，如果散热器压不住（超过 85℃），可以在 BIOS 里开启 Eco Mode（如 105W 档位）再测。

---

## 七、测试结束：如何干净切回 AI 开发？

玩几天测完收益和稳定性后，按以下顺序还原：

1. **停止挖矿**：进入 `tmux attach -t mine`，按 `Ctrl + C` 停止程序。
2. **确认矿池余额**：如果距离矿池最低打款额只差一点，决定是补跑一会儿凑够提现，还是直接放弃零头。
3. **清理环境**：
   - 若采用 **方案 A（独立测试 VM）**：直接关闭并销毁该测试 VM，在 PVE 中重新把两张 RTX 5070 Ti 挂载回你的 AI 开发 VM 开机即可（显卡断电/重启后功耗墙会自动恢复默认 TDP）。
   - 若采用 **方案 B（原 AI VM）**：删除 `~/miner` 目录，执行 `sudo nvidia-smi -pl 300`（恢复默认功耗墙，或直接重启 VM）。

---

## 附：安全与风控备忘
1. **闭源矿工软件不要放宿主机**：始终放在独立 VM 里，且不要在该 VM 中登录你的主力交易所、银行或保存 SSH 私钥。
2. **测试期间坚持“挖卖提”**：小币种波动剧烈，建议达到起付额后直接变现为 USDT/BTC，避免币价回撤吃掉电费。
3. **每日复盘一次电费账**：随时对照 [Hashrate.no](https://hashrate.no/) 或 [WhatToMine](https://whattomine.com/) 查看当日 PRL 净收益，跌破电费即停机。
