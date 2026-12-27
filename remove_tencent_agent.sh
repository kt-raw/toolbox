#!/bin/bash
set -euo pipefail

echo "===== 开始卸载腾讯云各类 Agent ====="

# 1. 停止并卸载 TAT 自动化助手
if [ -f /usr/local/qcloud/tat_agent/uninstall.sh ]; then
    echo "[+] 本地找到 TAT 卸载脚本，执行卸载"
    bash /usr/local/qcloud/tat_agent/uninstall.sh
else
    echo "[+] 拉取官方 TAT 卸载脚本"
    wget -qO - https://tat-1258344699.cos.accelerate.myqcloud.com/tat_agent/uninstall.sh || true
fi

# 2. 云镜 YunJing
echo "[+] 尝试卸载云镜"
wget -qO- https://cdn.jsdelivr.net/gh/lufei/TencentAgentRemove@master/remove.sh | bash || true

# 3. 云监控 barad
if [ -f /usr/local/qcloud/monitor/barad/admin/uninstall.sh ]; then
    echo "[+] 卸载 barad 云监控"
    bash /usr/local/qcloud/monitor/barad/admin/uninstall.sh || true
fi

# 4. sgagent 安全组件（如有）
systemctl stop sgagent 2>/dev/null || true
systemctl disable sgagent 2>/dev/null || true

# 5. 停止所有已知 qcloud 服务
for svc in tat_agent barad sgagent yunjing secu-tcs-agent; do
    systemctl stop "$svc" 2>/dev/null || true
    systemctl disable "$svc" 2>/dev/null || true
done

# 6. 删除目录残留
rm -rf /usr/local/qcloud /usr/local/sa /usr/local/agenttools

# 7. 删除配置残留
rm -f /etc/qcloudzone /etc/profile.d/qcloud.sh /etc/udev/rules.d/80-qcloud-nic.rules

# 8. 刷新 systemd
systemctl daemon-reload

echo
echo "===== 校验 ====="
echo "[进程检查]"
ps -ef | grep -E "tat_agent|barad|sgagent|YunJing|secu-tcs" | grep -v grep || echo "  无相关进程"
echo
echo "[systemd 服务检查]"
systemctl list-unit-files | grep -iE "qcloud|tat|barad|yunjing|sgagent" || echo "  无相关服务"
echo
echo "[/etc 残留文件检查]"
find /etc -iname "*qcloud*" -o -iname "*tat*" 2>/dev/null || echo "  无匹配文件"

echo
echo "完成。建议重启后再复核一遍。"
