**English** | [简体中文](./README.zh-CN.md)

# PVE + Dual RTX 5070 Ti Mining & Undervolt Tuning Kit

An end-to-end mining deployment and GPU undervolt tuning kit built on a **Proxmox VE host + Ubuntu mining VM (dual RTX 5070 Ti)**, complete with measured benchmark data, reusable scripts, and a boot-persistent systemd service. The same approach also works for undervolting GPUs on AI development machines.

## Headline Measured Results

| Metric | Value |
| --- | --- |
| Core clock offset | **+400 MHz @ 2450 MHz, fully stable** |
| Wall power (whole system) | **392 W** |
| Overall efficiency | **0.853 TH/W** |
| Stability | **11+ hours** at 66 °C with the side panel closed, `1489/0` (zero rejects) |

For the full tuning process and data, see [`docs/rtx5070ti-undervolt-tuning-report.en.md`](docs/rtx5070ti-undervolt-tuning-report.en.md).

## Repository Layout

```text
.
├── README.md                                 # This file (English)
├── README.zh-CN.md                           # 简体中文说明文档
├── docs/
│   ├── playbook.md                           # End-to-end playbook (Chinese)
│   ├── playbook.en.md                        # End-to-end playbook (English)
│   ├── rtx5070ti-undervolt-tuning-report.md    # +400 MHz undervolt report (Chinese)
│   ├── rtx5070ti-undervolt-tuning-report.en.md # +400 MHz undervolt report (English)
│   └── archive/                              # Archived earlier working notes
├── scripts/
│   ├── pve/
│   │   └── pve-mode.sh                       # PVE host mode switcher
│   ├── miner/
│   │   ├── start_prl.sh                      # Ubuntu mining VM startup script
│   │   └── sweep_vf.sh                       # GPU evenly-spaced V/F sweep script
│   └── gpu/
│       └── gpu_undervolt.py                  # Zero-dependency NVML undervolt script for AI boxes
└── systemd/
    └── krig-miner.service                    # systemd boot-persistent service unit
```

- Playbook: [docs/playbook.en.md](docs/playbook.en.md)
- Undervolt tuning report: [docs/rtx5070ti-undervolt-tuning-report.en.md](docs/rtx5070ti-undervolt-tuning-report.en.md)
- PVE mode switcher: [scripts/pve/pve-mode.sh](scripts/pve/pve-mode.sh)
- Mining startup script: [scripts/miner/start_prl.sh](scripts/miner/start_prl.sh)
- V/F sweep calibration script: [scripts/miner/sweep_vf.sh](scripts/miner/sweep_vf.sh)
- AI workstation undervolt script: [scripts/gpu/gpu_undervolt.py](scripts/gpu/gpu_undervolt.py)
- systemd service template: [systemd/krig-miner.service](systemd/krig-miner.service)

## Quick Start (3 Steps)

### 1. PVE host: switch the operating mode

Drop [scripts/pve/pve-mode.sh](scripts/pve/pve-mode.sh) onto the host as `/root/pve-mode.sh` and flip between "mining mode" and "daily mode" in one command (eliminates idle power draw and heat-soak interference):

```bash
chmod +x /root/pve-mode.sh
/root/pve-mode.sh mining   # or daily — see the script for details
```

### 2. Ubuntu mining VM: start mining + enable autostart

Deploy [scripts/miner/start_prl.sh](scripts/miner/start_prl.sh) and [systemd/krig-miner.service](systemd/krig-miner.service) to the mining VM:

```bash
sudo cp krig-miner.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now krig-miner
```

For a brand-new card, run [scripts/miner/sweep_vf.sh](scripts/miner/sweep_vf.sh) first to calibrate that card's stable frequency/voltage combination with an evenly-spaced V/F sweep.

### 3. Reuse on an AI workstation: zero-dependency undervolting

Copy [scripts/gpu/gpu_undervolt.py](scripts/gpu/gpu_undervolt.py) onto an Ubuntu AI workstation (e.g. `/usr/local/bin/`) — **no third-party Python packages required** (NVML only) — and run it as-is to cut power and thermals for inference/training workloads.

## Security & Sanitization Notes

- Every document and script in this repository is a **sanitized** version — no wallet addresses, pool accounts, IPs, passwords, or secrets are included.
- When deploying, the **only file you need to edit** is [scripts/miner/start_prl.sh](scripts/miner/start_prl.sh): fill in your own pool username and preferred pool nodes there. The [systemd/krig-miner.service](systemd/krig-miner.service) unit does **not** require any user-specific configuration — it simply launches `start_prl.sh` on boot.
- Never commit real wallet addresses, SSH private keys (`id_rsa*` / `id_ed25519*`), `.env` files, or other credentials — [.gitignore](.gitignore) is configured accordingly, but always double-check before committing.

## Disclaimer

This project is provided **for personal technical learning and research purposes only**. By using any part of it, you acknowledge and accept the following:

- **Hardware risk**: GPU overclocking/undervolting and locking frequency/voltage curves may cause system instability, crashes, or hardware damage, and may void your hardware warranty. Any such risk is borne solely by the user. Always validate stability yourself before long-running deployments.
- **Financial risk**: Mining profitability fluctuates with hashrate, coin prices, pool fees, and electricity costs. There is no guarantee of any profit, and mining may result in a net loss after accounting for power consumption and hardware wear.
- **Legal compliance**: You are solely responsible for complying with all laws and regulations applicable in your jurisdiction, including but not limited to those governing cryptocurrency mining, cryptocurrency trading, taxation, and energy usage. Verify legality locally before deploying anything in this repository.

## License

This project is licensed under the [MIT License](./LICENSE).
