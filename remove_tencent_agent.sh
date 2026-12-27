#!/usr/bin/env bash

# 校验 root
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: 请使用 root / sudo 执行"
    exit 1
fi

echo "======================================"
echo "  Tencent Cloud Agent Clean Tool"
echo "  卸载: TAT / 云镜YunJing / barad云监控 / sgagent"
echo "======================================"
echo ""

# TAT
if [ -f /usr/local/qcloud/tat_agent/uninstall.sh ]; then
    echo "[1/6] 本地 TAT 卸载脚本"
    bash /usr/local/qcloud/tat_agent/uninstall.sh 2>/dev/null || true
else
    echo "[1/6] 拉取官方 TAT 卸载脚本"
    wget -qO - https://tat-1258344699.cos.accelerate.myqcloud.com/tat_agent/uninstall.sh 2>/dev/null | sh || true
fi

# 云镜 YunJing
echo "[2/6] 卸载云镜 YunJing"
wget -qO- https://cdn.jsdelivr.net/gh/lufei/TencentAgentRemove@master/remove.sh 2>/dev/null | bash || true

# barad 云监控
if [ -f /usr/local/qcloud/monitor/barad/admin/uninstall.sh ]; then
    echo "[3/6] 卸载 barad 云监控"
    bash /usr/local/qcloud/monitor/barad/admin/uninstall.sh 2>/dev/null || true
fi

# 停止禁用服务
echo "[4/6] 停止 & 禁用腾讯 agent 服务"
SVC_LIST="tat_agent barad sgagent yunjing secu-tcs-agent"
for svc in $SVC_LIST; do
    systemctl stop "${svc}" 2>/dev/null || true
    systemctl disable "${svc}" 2>/dev/null || true
done

# 删除目录与残留配置
echo "[5/6] 清理目录、配置残留"
rm -rf /usr/local/qcloud /usr/local/sa /usr/local/agenttools
rm -f /etc/qcloudzone /etc/profile.d/qcloud.sh /etc/udev/rules.d/80-qcloud-nic.rules

systemctl daemon-reload

echo ""
echo "======================================"
echo "  校验结果"
echo "======================================"
echo "【运行进程】"
ps -ef | grep -E 'tat_agent|barad|sgagent|YunJing|secu-tcs-agent' | grep -v grep || echo ">> 无相关 Agent 进程"

echo ""
echo "【Systemd 服务】"
systemctl list-unit-files | grep -iE 'tat|barad|sgagent|yunjing|qcloud' || echo ">> 无相关 Agent 服务"

echo ""
echo "【/etc 目录残留】"
find /etc -iname "*qcloud*" -o -iname "*tat*" 2>/dev/null || echo ">> 无匹配 qcloud/tat 配置文件"

echo ""
echo "✅ 执行完成！建议 reboot 后复检。"
