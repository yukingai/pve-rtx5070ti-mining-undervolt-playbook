#!/bin/bash
# ============================================================
# start_prl.sh — Ubuntu 挖矿 VM 内 Kryptex Pearl (PRL) 启动脚本
# 平台: Ubuntu 24.04.3 LTS + 双 RTX 5070 Ti (PCIe 直通)
#       nvidia-driver-620-server-open (620.70.06) + krig-miner v1.8.2
#
# 放置路径: /root/miner/start_prl.sh
# 运行方式: 由 systemd 服务 krig-miner.service 拉起 (见同目录 krig-miner.service)
#           也可手动: /root/miner/start_prl.sh
#
# 黄金甜点参数 (11+ 小时实测定型):
#   --gpu-plimit 250   # 5070 Ti vBIOS 最低功耗墙 250W, 压不下去, 靠降压实现省电
#   --gpu-coffset 400  # V/F 曲线正偏移 +400 MHz = 降压省电
#   --gpu-cclock 2450  # 锁最高频 2450 MHz = 稳定 + 不冲高压区
#   效果: 双卡 334.64 TH/s / 单卡 ~148W / 66C / 整机墙上 392W / 0.853 TH/W
# ============================================================
cd /root/miner || exit 1

# === 必改项: 替换为你在 kryptex.com 主站 My Wallets 里拿到的 Auto-convert 用户名 ===
MINER_USER="<YOUR_KRYPTEX_USERNAME>"
WORKER="pve-5070ti-x2"

# 三节点容灾: 香港 22-26ms 主节点优先, 新加坡/全球备胎
# 踩坑: 宽带凌晨 PPPoE 重拨后矿工指数退避重连, 可能切到 246ms 全球节点导致 stale 偏高,
#       需 systemctl restart krig-miner 切回 HK 主节点。
POOL_MAIN="stratum+ssl://prl-hk.kryptex.network:8048"
POOL_SG="stratum+ssl://prl-sg.kryptex.network:8048"
POOL_GL="stratum+ssl://prl.kryptex.network:8048"

exec ./krig-miner \
  --url "$POOL_MAIN" \
  --url-failover "$POOL_SG" \
  --url-failover "$POOL_GL" \
  --user "$MINER_USER.$WORKER" \
  --gpu-plimit 250 \
  --gpu-coffset 400 \
  --gpu-cclock 2450 \
  --api-port 12000 \
  --no-tui \
  --log-file /root/miner/krig.log
