**English** | [简体中文](./playbook.md)

# Complete Handbook: Building, Tuning, and Monetizing a PVE + Dual RTX 5070 Ti Mining Server

> **Platform**: Proxmox VE host + ASUS AM5 motherboard (Super I/O `nct6799`, onboard MediaTek MT7922 WiFi `mt7921e`) + AMD Ryzen 9 9950X + 64GB DDR5
> **Miner**: Ubuntu 24.04.3 LTS VM (`<VM_HOSTNAME>`, example IP `<VM_IP>`, kernel `6.8.0-155-generic`, Secure Boot disabled) + PCIe passthrough of 2× RTX 5070 Ti (`01:00.0` / `03:00.0`, device ID `10de:2c05`)
> **Driver**: `nvidia-driver-620-server-open` (`620.70.06`) + precompiled module `linux-modules-nvidia-620-server-open-generic`
> **Final result (11+ hour acceptance run with side panel closed)**: `1489 accepted / 0 rejected`, dual-card temps 66.2℃ / 65.8℃, fans 59% / 58%, per-card power 147.9W / 149.1W, dual-card hashrate **334.64 TH/s**, wall power at steady state **392W**, whole-system efficiency **`0.853 TH/W`** (a **+47%** improvement over the stock 648W / 0.58 TH/W baseline)
>
> All sensitive values in this document use placeholders: `<YOUR_KRYPTEX_USERNAME>`, `<VM_IP>`, `<SSH_KEY_PATH>`. Replace each one before executing.

---

## Table of Contents

1. [Architecture: Isolation via PVE Virtualization](#1-architecture-isolation-via-pve-virtualization)
2. [PVE Host Tuning (pve-mode.sh)](#2-pve-host-tuning-pve-modesh)
3. [Pool & Wallet Registration (Kryptex)](#3-pool--wallet-registration-kryptex)
4. [Ubuntu VM Environment Setup](#4-ubuntu-vm-environment-setup)
5. [Downloading krig-miner & the Launch Script](#5-downloading-krig-miner--the-launch-script)
6. [systemd Autostart](#6-systemd-autostart)
7. [Undervolting with a Locked Clock (+400 MHz / 2450 MHz / 250W)](#7-undervolting-with-a-locked-clock-400-mhz--2450-mhz--250w)
8. [11+ Hour Stability Acceptance Data](#8-11-hour-stability-acceptance-data)
9. [Monetization: Gift Card Spending (Zero Risk of Card Freezes)](#9-monetization-gift-card-spending-zero-risk-of-card-freezes)
10. [Nine Pitfalls & Hard-Won Lessons](#10-nine-pitfalls--hard-won-lessons)
11. [Wrap-Up: Cleanly Switching Back to AI Development](#11-wrap-up-cleanly-switching-back-to-ai-development)
12. [Bundled Scripts: Inventory & Usage](#12-bundled-scripts-inventory--usage)

---

## 1. Architecture: Isolation via PVE Virtualization

**Core principle: never install mining software directly on the PVE host.** Mining software is a closed-source binary, so run it in a dedicated VM; when testing is done, destroy the VM and your AI development environment is untouched.

Create a new VM `<VM_HOSTNAME>`: 4–8 vCPU, 8–16GB RAM, 30GB disk. During testing, pass both GPUs through to it via PCIe (the original AI VM stays powered off).

### Dual-GPU Passthrough Checklist on PVE (skip if already configured)

1. Enable **SVM** and **IOMMU** in the motherboard BIOS.
2. In the PVE `/etc/default/grub`, `GRUB_CMDLINE_LINUX_DEFAULT` must contain (AMD platform):
   ```
   amd_iommu=on iommu=pt
   ```
   Then run `update-grub` and reboot.
3. The GPUs should be claimed by `vfio-pci` (the host must not load `nvidia` / `nouveau`). Verify:
   ```bash
   lspci -nnk -s 01:00.0 ; lspci -nnk -s 03:00.0
   # Kernel driver in use: vfio-pci
   ```
4. Test VM hardware configuration:
   - Machine: `q35`
   - BIOS: `OVMF (UEFI)` (Secure Boot disabled)
   - CPU type: `host`
   - PCI devices: the two RTX 5070 Ti cards (`01:00.0`, `03:00.0`), with `All Functions`, `ROM-Bar`, and `PCI-Express` checked

---

## 2. PVE Host Tuning

The one-shot script `pve-mode.sh` wraps all of the following operations (see [Bundled Scripts](#12-bundled-scripts-inventory--usage)); the equivalent manual commands are given here.

### 1. CPU power saving (while mining)

The PVE default `performance` governor makes an idle 9950X frequently boost to 5.5 GHz (~46W at idle). GPU mining barely touches the CPU, so switching to a power-saving mode costs no hashrate:

```bash
echo powersave | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null
if [ -f /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference ]; then
  echo balance_power | tee /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference >/dev/null
fi
echo 0 > /sys/devices/system/cpu/cpufreq/boost 2>/dev/null || true
```

> The 9950X's dual CCDs plus a separate I/O die have a ~20–25W baseline draw; after switching, CPU package power drops to **~26–30W**.

### 2. Unload idle WiFi / Bluetooth

```bash
for m in btusb btrtl btbcm btintel bluetooth mt7921e mt792x_pci mt76; do
  lsmod | grep -q "^${m} " && modprobe -r "$m" 2>/dev/null
done
```

### 3. Taking over chassis exhaust fans (nct6799)

```bash
modprobe nct6775
# Make it load automatically at boot (fix for Pitfall ⑤ — this step is mandatory!)
echo "nct6775" > /etc/modules-load.d/nct6775.conf

# Locate the hwmon directory automatically (do NOT hardcode hwmon8 — numbering changes across reboots)
HWMON=$(dirname "$(grep -l "nct6799" /sys/class/hwmon/hwmon*/name | head -n 1)")
echo "Using: $HWMON"

# Inspect each fan
for i in 1 2 3 4 5 7; do
  printf "Fan%s: %4s RPM | PWM: %3s | Mode: %s\n" "$i" \
    "$(cat "$HWMON/fan${i}_input" 2>/dev/null || echo -)" \
    "$(cat "$HWMON/pwm${i}" 2>/dev/null || echo -)" \
    "$(cat "$HWMON/pwm${i}_enable" 2>/dev/null || echo -)"
done

# Set the exhaust (pwm2, linked to Fan2+Fan5) to 80% (204/255)
echo 1 > "$HWMON/pwm2_enable"
echo 204 > "$HWMON/pwm2"
```

> Pitfall ⑥: a 4-pin PWM fan will not stop when set to `0`. The fastest way to find the exhaust port is by "reverse deduction" — leave the other fans on BIOS auto control, push one slot at a time to 100%, and listen for which vent's airflow changes.

### 4. Restoring AI development mode

```bash
echo 1 > /sys/devices/system/cpu/cpufreq/boost 2>/dev/null || true
echo performance | tee /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor >/dev/null
HWMON=$(dirname "$(grep -l "nct6799" /sys/class/hwmon/hwmon*/name | head -n 1)")
for i in 1 2 3 4 5 7; do echo 5 > "$HWMON/pwm${i}_enable" 2>/dev/null; done
# WiFi: modprobe mt7921e, or simply reboot the host
```

---

## 3. Pool & Wallet Registration (Kryptex)

### 1. Why mine Pearl (PRL)?

Pearl's `pearlhash` algorithm (a Tensor-Core-heavy matrix multiplication workload) was the **top-paying GPU coin** of 2026, yielding about **1.8×** the second-place coin, Quantus.

### 2. Why the Kryptex pool?

| Advantage | Details |
| :--- | :--- |
| PPS+ settlement | Only a **3%** fee; stable earnings, no luck required |
| Official `krig-miner` | **0% developer fee** |
| Hong Kong node | `stratum+ssl://prl-hk.kryptex.network:8048`, measured latency **22–26ms** |
| Auto-convert | Earnings are auto-converted to BTC / USDT, no need to sell small coins yourself |
| Low payout threshold | Withdraw once you hold **1.5 USDT** or **0.00001 BTC** (Lightning Network) |

### 3. Registration gotchas (important!)

- `pool.kryptex.com` is the **pool's frontend page and has no sign-up button** — many people get stuck here.
- Register on the main site instead: **`https://www.kryptex.com`**.
- After registering, click **`My Wallets`** in the top-right corner and grab the **`Auto-convert username`**, which looks like `krxXXXXXXX`. The rest of this document uses the placeholder `<YOUR_KRYPTEX_USERNAME>`.
- The username format when connecting to the pool is `<YOUR_KRYPTEX_USERNAME>.<rig-name>`, e.g. `krxXXXXXXX.pve-5070ti-x2`.

---

## 4. Ubuntu VM Environment Setup

### 1. Passwordless SSH with keys

In PowerShell on the Windows management machine:

```powershell
ssh-keygen -t ed25519 -f "$env:USERPROFILE\.ssh\id_ed25519_pve_miner"
type "$env:USERPROFILE\.ssh\id_ed25519_pve_miner.pub" | ssh root@<VM_IP> "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys"
# From now on, log in with:
ssh -i "$env:USERPROFILE\.ssh\id_ed25519_pve_miner" root@<VM_IP>
```

### 2. Installing the driver (the key point for RTX 50 series)

**The RTX 5070 Ti is Blackwell architecture and requires the `-server-open` open-source kernel module driver** (Pitfall ①). Ubuntu's precompiled modules are recommended to avoid DKMS build failures:

```bash
sudo apt update
sudo apt install -y ubuntu-drivers-common tmux curl tar
sudo apt install -y nvidia-driver-620-server-open linux-modules-nvidia-620-server-open-generic
sudo reboot
```

After rebooting, verify both GPUs are recognized:

```bash
nvidia-smi
# Should show two NVIDIA GeForce RTX 5070 Ti, Driver Version: 620.70.06
lspci | grep -i nvidia   # Should list 01:00.0 and 03:00.0
```

---

## 5. Downloading krig-miner & the Launch Script

### 1. Download (Pitfall ④)

**Pitfall**: Directly downloading the 114MB miner package from GitHub often hangs, and **don't grab the wrong `arm64` package** — x86 servers need `linux-x64`. Either route works:

```bash
mkdir -p /root/miner && cd /root/miner

# Route A: GitHub mirror acceleration
wget -O krig-miner-1.8.2-linux-x64.tar.gz \
  "https://ghfast.top/https://github.com/kryptex/krig-miner/releases/download/v1.8.2/krig-miner-1.8.2-linux-x64.tar.gz"

# Route B: download via proxy on the management machine, then scp it up
# scp krig-miner-1.8.2-linux-x64.tar.gz root@<VM_IP>:/root/miner/

tar -xzf krig-miner-1.8.2-linux-x64.tar.gz
chmod +x krig-miner
./krig-miner --version   # Confirm v1.8.2 and that it runs
```

> Pitfall ③: `lolMiner` / `Rigel` **do not support the `pearlhash` algorithm**; you must use `krig-miner` (0% dev fee) or `SRBMiner-MULTI`.

### 2. Launch script `/root/miner/start_prl.sh`

For the full contents, see [scripts/miner/start_prl.sh](../scripts/miner/start_prl.sh). The key parameters:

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

- **HK / SG / Global three-node failover**: the Hong Kong primary node (22–26ms) first, with Singapore and Global as backups.
- `--gpu-plimit 250`: 250W power limit (the vBIOS minimum, see Pitfall ②).
- `--gpu-coffset 400` / `--gpu-cclock 2450`: +400 MHz offset undervolt + a 2450 MHz clock cap (the golden sweet spot; details in Section 7).
- `--no-tui`: run headless in the background (required for systemd).
- `--api-port 12000`: local API for monitoring.

Deployment:

```bash
chmod +x /root/miner/start_prl.sh
# Edit <YOUR_KRYPTEX_USERNAME> in the script manually, then do a trial run:
/root/miner/start_prl.sh   # Success = seeing "Connected to pool" + "Accepted share"; Ctrl+C to quit
tail -f /root/miner/krig.log
```

---

## 6. systemd Autostart

For the full template, see [systemd/krig-miner.service](../systemd/krig-miner.service):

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

Deployment and management:

```bash
cp krig-miner.service /etc/systemd/system/krig-miner.service
systemctl daemon-reload
systemctl enable --now krig-miner

# Common management commands
systemctl status krig-miner        # Service status
systemctl restart krig-miner       # Restart (Pitfall ⑧: use this to switch back to the HK primary after a network blip lands you on the wrong node)
journalctl -u krig-miner -f        # Service logs
tail -f /root/miner/krig.log       # Miner logs
curl -s http://127.0.0.1:12000     # API status (if enabled)
systemctl stop krig-miner          # Stop mining
```

---

## 7. Undervolting with a Locked Clock

### 1. The hardware floor (Pitfall ②)

Testing with `nvidia-smi -q -d POWER` confirms: the 5070 Ti's vBIOS **hard-locks the minimum power limit at 250W**, and `nvidia-smi -pl 200` fails outright. So **you cannot save power by lowering the power limit** — the only way to undervolt is a "positive offset + locked max clock".

### 2. How it works (both parts are required)

- **`--gpu-coffset 400` (shift the V/F curve up +400 MHz)**: lets the chip hit the target frequency at a lower voltage point → less power, less heat.
- **`--gpu-cclock 2450` (cap the clock)**: stops the card from riding the shifted curve into the 3100+ MHz high-voltage instability zone → stable, no power wall, no driver crashes.
- Offset without a clock cap: power rebounds to 250W and the card crashes instantly in the high-frequency band.

### 3. Measured sweep data (calibrated over three rounds with a wall meter)

Holding `+400 MHz` fixed, 35 seconds per step × 3 rounds:

| Step | 3 wall-meter readings | Steady-state whole-system efficiency |
| :--- | :--- | :---: |
| `2300 MHz` | 368 / 382 / 379W | ~0.855 TH/W |
| **`2450 MHz` (final choice 🏆)** | 396 / 402 / 399W (steady state 392W) | **0.853 TH/W** |
| `2600 MHz` | 439 / 438 / 440W | 0.810 TH/W |
| `2750 MHz` | 505 / 503 / 499W | 0.753 TH/W |

Going `2450 → 2600` costs **+47W (+12% total system power)** for only **+21.3 TH/s (+6.4% hashrate)** — the marginal efficiency falls to 0.453 TH/W, so 2450 is the final choice. Reuse [scripts/miner/sweep_vf.sh](../scripts/miner/sweep_vf.sh) to run the same sweep calibration on new GPUs.

### 4. Scenario preset table (`gpu_undervolt.py` profiles)

| Scenario | Offset | Clock cap | Power limit | System power | Notes |
| :--- | :---: | :---: | :---: | :---: | :--- |
| Mining / silent daily use (`eco`) | +400 | 2450 | 250W | 392W | Efficiency 0.853 TH/W |
| LLM inference (`llm`) | +250 | 2550 | 250W | ~430W | No loss in token speed, +150MHz headroom |
| Fine-tuning (`train`) | +150 | 2650 | 250W | ~470W | NaN-proof, 100% numerically stable |
| Stock defaults (`reset`) | +0 | Uncapped (~2767) | 300W | ~648W | Efficiency only 0.58 TH/W |

---

## 8. 11+ Hour Stability Acceptance Data

**Conditions**: side panel closed + PVE `pwm2` exhaust at 80% + continuous run at `2450 MHz (+400)`.

| Metric | Value |
| :--- | :--- |
| Valid shares | **`1489 accepted / 0 rejected`** (zero hardware errors, zero driver drops) |
| Dual-card temps | **66.2℃ / 65.8℃** |
| Dual-card fans | **59% / 58%** |
| Per-card power | **147.9W / 149.1W** |
| Dual-card hashrate | **334.64 TH/s** |
| Measured steady-state wall power | **392W** |
| Whole-system efficiency | **`0.853 TH/W`** (stock defaults: 648W / 0.58 TH/W, a **+47%** improvement) |

### Daily monitoring cheat sheet

| Scenario | Command |
| :--- | :--- |
| Live logs | `tail -f /root/miner/krig.log` |
| Temps & power | `watch -n 2 nvidia-smi` |
| Max power saving (2100 MHz) | `nvidia-smi -i 0 -lgc 300,2100 && nvidia-smi -i 1 -lgc 300,2100` |
| Restore default clocks | `nvidia-smi -i 0 -rgc && nvidia-smi -i 1 -rgc` |
| Stop completely | `systemctl stop krig-miner` |
| Restart mining | `systemctl restart krig-miner` |

---

## 9. Monetization: Gift Card Spending (Zero Risk of Card Freezes)

### 1. Platforms

- **Bitrefill** (`https://www.bitrefill.com`): switch region to **China**. JD e-gift cards start at 50 CNY (measured: 50 CNY ≈ $7.97 USD); mobile top-ups/data plans and Steam cards also available.
- **Cryptorefills** (`https://www.cryptorefills.com`): switch region/language to **China / Chinese**. JD e-gift cards start at **¥30** (supports ¥30/50/100/200/1000/2000/5000; measured: ¥30 ≈ 0.00010637 BTC); Tmall, DiDi, mobile top-ups and more are also available, with Alipay top-up vouchers supported in some periods.

### 2. Payment tips

- **Prefer Bitcoin via Lightning Network from your Kryptex withdrawal**: near-instant, near-zero fees, and avoids the order timing out.
- If using **USDT BEP20**: Kryptex deducts a flat **0.5 USDT** fee, and the "you receive" net amount on the right must be **≥ the order's exact amount**, or the order fails for insufficient payment.
- **Always use a fresh address for every order — never reuse one** (address reuse easily trips risk controls).

### 3. Why gift cards instead of mainland bank cards / high-frequency C2C

Mainland bank cards (including CMB Mastercard and similar) can trigger anti-fraud risk controls, account freezes, or demands to explain the source of funds when they receive crypto-related money. High-frequency C2C over-the-counter trading risks receiving "dirty money" (proceeds of crime), which leads to judicial freezes on your bank card. Spending via **gift cards directly** means the counterparty is a legitimate e-commerce platform and the money trail stays clean — the first choice for zero risk of card freezes.

---

## 10. Nine Pitfalls & Hard-Won Lessons

1. **Blackwell (50 series) requires the `-server-open` open-source kernel module driver**: neither the proprietary driver nor older open kernel modules work properly on Blackwell; Ubuntu's precompiled module `linux-modules-nvidia-620-server-open-generic` avoids DKMS build failures.
2. **The 5070 Ti vBIOS floors the power limit at 250W**: `nvidia-smi -pl 200` errors out. Power saving is only possible via a "positive offset + locked max clock" (a V/F curve shift).
3. **`lolMiner` / `Rigel` do not support `pearlhash`**: use `krig-miner` (0% dev fee, recommended) or `SRBMiner-MULTI`.
4. **Direct GitHub downloads of the 114MB miner package hang + don't grab the wrong `arm64` build**: x86 servers need the `linux-x64` package; use the `ghfast.top` mirror, or download via proxy on the management machine and `scp` it up.
5. **`nct6775` does not auto-load after a PVE reboot**: the script's grep finds no hwmon, `dirname` returns an empty string, and `echo > "/pwm2"` silently creates an empty file under `/root`. Fix: write `/etc/modules-load.d/nct6775.conf` for boot-time auto-load + add an empty-path guard inside the script (built into `pve-mode.sh`).
6. **A 4-pin PWM fan will not stop when set to `0`**: to locate the exhaust port, use the "others on auto + one slot at 100%" reverse-deduction method, which quickly pinpoints `pwm2` (linked to `Fan2 + Fan5`).
7. **Thermal soak and fan lag during sweeps**: jumping straight from a hot `2750 MHz` step down to `2300 MHz` burns an extra **10–14W** within 35 seconds, due to residual die heat and fans that haven't slowed yet. Idle 3–5 minutes between steps and take steady-state readings.
8. **Pre-dawn PPPoE redial on the broadband line**: the internet dropped for 20 minutes and the miner's exponential backoff (backing off up to 289s) dragged `nvidia-smi` to 0%/9W; after reconnection it may land on the 246ms Global backup node, inflating `stale` shares. `systemctl restart krig-miner` switches back to the 23ms HK primary.
9. **Earnings statistics misconceptions**: the website's 24h hashrate average is dragged down by downtime (even a 20-minute outage counts into the average); for earnings, watch `Pending` vs `Available` (`Available` is what you can actually withdraw, after a confirmation period). Also, **don't mine Monero with the 9950X on the side**: at the same ~180W draw the net daily profit is only ~¥2, and it just heats up the case.

---

## 11. Wrap-Up: Cleanly Switching Back to AI Development

1. `systemctl disable --now krig-miner` to stop mining and disable autostart.
2. Confirm your Kryptex balance has been withdrawn (or write off the dust).
3. In PVE, shut down and destroy the test VM (or keep it for reuse), and attach both GPUs back to the AI development VM.
4. On the PVE host, run `./pve-mode.sh normal` (rebooting the host also restores everything automatically).
5. After a power cycle/reboot, the GPUs' power limit and offset revert to the default TDP automatically.

---

## 12. Bundled Scripts: Inventory & Usage

All scripts live under the `scripts\` directory alongside this document; additionally, there is a pre-existing AI development machine undervolt script [`scripts/gpu/gpu_undervolt.py`](../scripts/gpu/gpu_undervolt.py).

### 1. `scripts/pve/pve-mode.sh` — One-shot PVE host mode switcher

- **What it is**: wraps every host operation from Section 2 (CPU power saving/restore, per-module unloading of WiFi `mt7921e` and Bluetooth `btusb`, `nct6799` exhaust fan control), with a defensive path check when nct6775 isn't loaded (fix for Pitfall ⑤).
- **Where it goes**: `/root/pve-mode.sh` on the PVE host (`chmod +x` before use).
- **How to run** (from the PVE web UI: Node → Shell, as root):
  ```bash
  /root/pve-mode.sh mining 80    # Mining mode, exhaust 80% (options: 60/80/100)
  /root/pve-mode.sh normal       # Restore AI development mode
  /root/pve-mode.sh status       # Show CPU/fan/GPU passthrough status
  ```

### 2. `scripts/miner/start_prl.sh` — Ubuntu mining launch script

- **What it is**: a wrapper for launching `krig-miner`, containing the `<YOUR_KRYPTEX_USERNAME>` placeholder, HK/SG/Global three-node failover, the golden sweet spot parameters (`+400 MHz` / `2450 MHz` / `250W`), `--no-tui`, and logging.
- **Where it goes**: `/root/miner/start_prl.sh` inside the Ubuntu VM.
- **How to run**: first edit in your `<YOUR_KRYPTEX_USERNAME>`, `chmod +x`, then let systemd start it (recommended), or run `/root/miner/start_prl.sh` manually for a trial run.

### 3. `systemd/krig-miner.service` — systemd autostart template

- **What it is**: the service unit file from Section 6 (`ExecStartPre=/bin/sleep 5`, `Restart=on-failure`, `RestartSec=15`).
- **Where it goes**: `/etc/systemd/system/krig-miner.service` inside the Ubuntu VM.
- **How to run**: `systemctl daemon-reload && systemctl enable --now krig-miner`.

### 4. `scripts/miner/sweep_vf.sh` — Reusable evenly-spaced V/F sweep calibration script

- **What it is**: holds one V/F offset fixed, runs timed measurement points across evenly spaced clock steps, and prints temps/power/fans — pair it with a wall power meter and manual notes to find the marginal-efficiency knee (cooldown idle periods are built in for Pitfall ⑦).
- **Where it goes**: any Linux machine with the NVIDIA driver installed.
- **How to run** (root):
  ```bash
  sudo bash sweep_vf.sh --offset 400 --clocks 2300,2450,2600,2750 --dur 35 --rounds 3
  ```

### 5. `scripts/gpu/gpu_undervolt.py` — AI dev machine undervolt script

- **What it is**: an NVML-based undervolt & clock-lock tool with zero third-party dependencies, offering `llm / train / eco / custom / reset / status` profiles.
- **Where it goes**: inside the Ubuntu AI development VM, e.g. `/usr/local/bin/gpu_undervolt.py`.
- **How to run** (root):
  ```bash
  sudo python3 gpu_undervolt.py eco      # Mining/silent profile +400/2450
  sudo python3 gpu_undervolt.py llm      # Inference profile +250/2550
  sudo python3 gpu_undervolt.py status   # Show current status
  sudo python3 gpu_undervolt.py reset    # Restore stock defaults
  ```

---

*End of handbook · 2026-12-15 · Based on 5-phase measured testing and 11+ hour extended acceptance data*
