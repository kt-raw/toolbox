#!/usr/bin/env bash

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: 请使用 root / sudo 执行"
    exit 1
fi

echo "======================================"
echo "  Tencent Cloud Agent Clean Tool"
echo "  卸载: TAT / 云镜YunJing / barad云监控 / sgagent"
echo "======================================"
echo ""

if [ -f /usr/local/qcloud/tat_agent/uninstall.sh ]; then
    echo "[1/7] 本地 TAT 卸载脚本"
    bash /usr/local/qcloud/tat_agent/uninstall.sh 2>/dev/null || true
else
    echo "[1/7] 拉取官方 TAT 卸载脚本"
    wget -qO - https://tat-1258344699.cos.accelerate.myqcloud.com/tat_agent/uninstall.sh 2>/dev/null | sh || true
fi

echo "[2/7] 卸载云镜 YunJing"
wget -qO- https://cdn.jsdelivr.net/gh/lufei/TencentAgentRemove@master/remove.sh 2>/dev/null | bash || true

if [ -f /usr/local/qcloud/monitor/barad/admin/uninstall.sh ]; then
    echo "[3/7] 卸载 barad 云监控"
    bash /usr/local/qcloud/monitor/barad/admin/uninstall.sh 2>/dev/null || true
fi

echo "[4/7] 停止 & 禁用腾讯 agent 服务"
SVC_LIST="tat_agent barad sgagent yunjing secu-tcs-agent"
for svc in $SVC_LIST; do
    systemctl stop "${svc}" 2>/dev/null || true
    systemctl disable "${svc}" 2>/dev/null || true
done

echo "[5/7] 删除服务单元文件、目录、配置残留"
rm -f /etc/systemd/system/tat_agent.service
rm -rf /usr/local/qcloud /usr/local/sa /usr/local/agenttools
rm -f /etc/qcloudzone /etc/profile.d/qcloud.sh /etc/udev/rules.d/80-qcloud-nic.rules

echo "[6/7] 清理临时文件、日志、pid 残留"
rm -rf /tmp/yunjing_install /tmp/yunjing_install_nohup
rm -f /var/log/qcloud_action.log /run/.barad_agent.pid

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
