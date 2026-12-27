#!/bin/bash
set -e

if [ "$(id -u)" -ne 0 ]; then
    echo -e "\n❌ 请用 sudo 或 root 运行\n"
    exit 1
fi

echo -e "\n====================================="
echo "     阿里云盾 / 助手 / 监控 强力卸载   "
echo "         适用于 Ubuntu 系统          "
echo -e "=====================================\n"

# 1. 卸载阿里云盾（安骑士）
echo "[1/5] 卸载阿里云盾（安骑士）"
curl -sSL http://update.aegis.aliyun.com/download/uninstall.sh | bash || true
curl -sSL http://update.aegis.aliyun.com/download/quartz_uninstall.sh | bash || true
rm -rf /usr/local/aegis /var/log/aegis /etc/init.d/aegis*
rm -f /etc/systemd/system/aegis.service /usr/lib/systemd/system/aegis.service

# 2. 强力干掉阿里云助手
echo "[2/5] 彻底清理阿里云助手"
pkill -f aliyun-service 2>/dev/null || true
pkill -f assist_daemon 2>/dev/null || true

/usr/local/share/assist-daemon/assist_daemon --stop 2>/dev/null || true
/usr/local/share/assist-daemon/assist_daemon --delete 2>/dev/null || true

rm -rf /usr/local/share/aliyun-assist
rm -rf /usr/local/share/assist-daemon
rm -rf /usr/sbin/aliyun-service
rm -rf /etc/systemd/system/aliyun.service
rm -rf /etc/init.d/aliyun-service
rm -rf /var/log/aliyun-assist
rm -f /tmp/aliyun_assist_service.sock

# 3. 卸载云监控，补全服务、配置目录清理
echo "[3/5] 卸载云监控"
pkill -f cloudmonitor 2>/dev/null || true
/usr/local/cloudmonitor/cloudmonitorCtl.sh stop 2>/dev/null || true
/usr/local/cloudmonitor/cloudmonitorCtl.sh uninstall 2>/dev/null || true
systemctl stop cloudmonitor.service 2>/dev/null || true
systemctl disable cloudmonitor.service 2>/dev/null || true
rm -rf /usr/local/cloudmonitor
rm -rf /etc/cloudmonitor
rm -f /etc/systemd/system/cloudmonitor.service /usr/lib/systemd/system/cloudmonitor.service

# 4. 再杀一遍所有阿里云相关进程
echo "[4/5] 强制结束残留进程"
pkill -f 'AliYunDun' 2>/dev/null || true
pkill -f 'aegis' 2>/dev/null || true
pkill -f 'aliyun' 2>/dev/null || true
pkill -f 'assist' 2>/dev/null || true
pkill -f 'argusagent' 2>/dev/null || true

# 5. 刷新服务
echo "[5/5] 重载系统服务"
systemctl daemon-reload 2>/dev/null || true

echo -e "\n====================================="
echo "              清理完成               "
echo -e "=====================================\n"

# 增强校验：进程 + systemd 服务 + 目录
echo "===== 阿里云盾/安骑士 ====="
ps aux | grep -E "AliYunDun|aegis" | grep -v grep || echo "✅ 无进程"
systemctl list-unit-files | grep -E 'aegis' || echo "✅ 无 aegis 服务单元"
ls -ld /usr/local/aegis 2>/dev/null || echo "✅ aegis 目录不存在"

echo -e "\n===== 阿里云助手 ====="
ps aux | grep -E "aliyun-service|assist-daemon" | grep -v grep || echo "✅ 无进程"
systemctl list-unit-files | grep -E 'aliyun|assist' || echo "✅ 无助手服务单元"
ls -ld /usr/local/share/aliyun-assist /usr/local/share/assist-daemon 2>/dev/null || echo "✅ 助手目录不存在"

echo -e "\n===== 云监控 ====="
ps aux | grep -E "cloudmonitor|argus" | grep -v grep || echo "✅ 无进程"
systemctl list-unit-files | grep -E 'cloudmonitor|argus' || echo "✅ 无云监控服务单元"
ls -ld /usr/local/cloudmonitor /etc/cloudmonitor 2>/dev/null || echo "✅ 云监控目录不存在"

echo -e "\n🎉 清理脚本执行完毕，建议重启服务器后再复测一遍！\n"
