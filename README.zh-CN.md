[English](./README.md) | **简体中文**

# PVE + 双 RTX 5070 Ti 挖矿与降压调优方案

基于 **Proxmox VE 宿主机 + Ubuntu 挖矿虚拟机（双 RTX 5070 Ti）** 的一站式挖矿部署与显卡降压调优方案，含完整的实测数据、可复用脚本与开机自启配置。方案同样适用于 AI 开发机的显卡降压复用。

## 核心实测亮点

| 指标 | 数值 |
| --- | --- |
| 核心频率偏移 | **+400 MHz / 2450 MHz 稳跑** |
| 插座整机功耗 | **392 W** |
| 整机能效 | **0.853 TH/W** |
| 稳定性 | 盖侧板 66℃ 稳跑 **11+ 小时**，`1489/0`（拒绝 0） |

详细调优过程与数据见 [`docs/rtx5070ti-undervolt-tuning-report.md`](docs/rtx5070ti-undervolt-tuning-report.md)。

## 目录结构

```text
.
├── README.md                                 # 英文版说明文档
├── README.zh-CN.md                           # 本文件（简体中文）
├── docs/
│   ├── playbook.md                           # 全流程主手册（中文）
│   ├── playbook.en.md                        # 全流程主手册（英文）
│   ├── rtx5070ti-undervolt-tuning-report.md  # +400 MHz 降压实测报告（中文）
│   ├── rtx5070ti-undervolt-tuning-report.en.md # +400 MHz 降压实测报告（英文）
│   └── archive/                              # 早期过程文档归档
├── scripts/
│   ├── pve/
│   │   └── pve-mode.sh                       # PVE 宿主机模式切换
│   ├── miner/
│   │   ├── start_prl.sh                      # Ubuntu 挖矿机启动脚本
│   │   └── sweep_vf.sh                       # 显卡等间距扫频脚本
│   └── gpu/
│       └── gpu_undervolt.py                  # AI 开发机零依赖 NVML 降压脚本
└── systemd/
    └── krig-miner.service                    # systemd 开机自启服务
```

- 主手册：[docs/playbook.md](docs/playbook.md)
- 降压实测报告：[docs/rtx5070ti-undervolt-tuning-report.md](docs/rtx5070ti-undervolt-tuning-report.md)
- PVE 模式切换脚本：[scripts/pve/pve-mode.sh](scripts/pve/pve-mode.sh)
- 挖矿启动脚本：[scripts/miner/start_prl.sh](scripts/miner/start_prl.sh)
- 扫频校准脚本：[scripts/miner/sweep_vf.sh](scripts/miner/sweep_vf.sh)
- AI 开发机降压脚本：[scripts/gpu/gpu_undervolt.py](scripts/gpu/gpu_undervolt.py)
- systemd 服务模板：[systemd/krig-miner.service](systemd/krig-miner.service)

## 快速上手（3 步）

### 1. PVE 宿主机：切换运行模式

将 [scripts/pve/pve-mode.sh](scripts/pve/pve-mode.sh) 放到宿主机 `/root/pve-mode.sh`，一键在「挖矿模式」与「日常模式」间切换（消除无关功耗与积热干扰）：

```bash
chmod +x /root/pve-mode.sh
/root/pve-mode.sh mining   # 或 daily，详见脚本内说明
```

### 2. Ubuntu 挖矿机：启动挖矿 + 开机自启

将 [scripts/miner/start_prl.sh](scripts/miner/start_prl.sh) 与 [systemd/krig-miner.service](systemd/krig-miner.service) 部署到挖矿虚拟机：

```bash
sudo cp krig-miner.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now krig-miner
```

新显卡建议先用 [scripts/miner/sweep_vf.sh](scripts/miner/sweep_vf.sh) 做等间距扫频，校准出该卡的稳定频率/电压组合。

### 3. AI 开发机复用：零依赖降压

将 [scripts/gpu/gpu_undervolt.py](scripts/gpu/gpu_undervolt.py) 拷贝到 Ubuntu AI 开发机（如 `/usr/local/bin/`），**无需安装任何 Python 第三方库**（仅依赖 NVML），直接运行即可为推理/训练负载降压节能。

## 安全与脱敏提醒

- 本仓库所有文档与脚本均为**已脱敏**版本，不包含钱包地址、矿池账号、IP、密码与密钥等敏感信息。
- 部署时**唯一需要修改**的文件是 [scripts/miner/start_prl.sh](scripts/miner/start_prl.sh)：只需在其中填入你自己的矿池用户名与节点即可。[systemd/krig-miner.service](systemd/krig-miner.service) 无需任何用户侧配置，仅负责在开机时拉起 `start_prl.sh` 脚本。
- 请勿将真实的钱包地址、SSH 私钥（`id_rsa*` / `id_ed25519*`）、`.env` 等凭据提交到仓库——[.gitignore](.gitignore) 已按此规则配置，但仍请提交前自查。

## 免责声明

本项目**仅供个人技术学习与研究参考**。使用本项目任何内容即表示您已知悉并接受以下条款：

- **硬件风险**：显卡超频/降压及锁频锁压可能导致系统不稳定、死机甚至硬件损坏，且可能失去厂商质保，相关风险由使用者自行承担。长期部署前请务必自行验证稳定性。
- **收益风险**：挖矿收益随算力行情、币价、矿池费率与电价波动，不构成任何盈利承诺；计入电费与硬件损耗后可能产生净亏损。
- **合规责任**：您有责任遵守所在地的全部法律法规，包括但不限于加密货币挖矿、加密货币交易、税务及用电相关规定。部署前请先确认当地政策是否允许。

## License / 许可证

本项目基于 [MIT License](./LICENSE) 开源。
