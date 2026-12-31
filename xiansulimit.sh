
#!/usr/bin/env bash
#
# limit - simple whole-server, symmetric bandwidth shaper for Linux
# Uses tc + CAKE + IFB. No XBoard/Xray/sing-box integration.
#
# Commands:
#   limit install
#   limit set 23.5
#   limit status
#   limit remove
#
set -Eeuo pipefail

APP="limit"
BIN="/usr/local/sbin/limit"
STATE_DIR="/etc/limit"
STATE_FILE="${STATE_DIR}/state"
UNIT_FILE="/etc/systemd/system/limit-shaper.service"
IFB="ifb-lim0"
FILTER_PREF="49152"

log()  { printf '[%s] %s\n' "$APP" "$*"; }
warn() { printf '[%s] WARNING: %s\n' "$APP" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$APP" "$*" >&2; exit 1; }

need_root() {
  [[ "${EUID}" -eq 0 ]] || die "请使用 root 运行。"
}

have() { command -v "$1" >/dev/null 2>&1; }

detect_os() {
  [[ -r /etc/os-release ]] || die "找不到 /etc/os-release，无法识别系统。"
  . /etc/os-release
  printf '%s %s\n' "${ID:-unknown}" "${VERSION_ID:-unknown}"
}

install_iproute() {
  have tc && have ip && return 0

  [[ -r /etc/os-release ]] || die "无法识别包管理器；请先安装 iproute/iproute2。"
  . /etc/os-release

  log "正在安装 iproute 工具..."

  case "${ID:-}" in
    ubuntu|debian)
      have apt-get || die "找不到 apt-get。"
      apt-get update
      DEBIAN_FRONTEND=noninteractive apt-get install -y iproute2
      ;;
    centos|rhel|rocky|almalinux|ol|fedora|amzn)
      if have dnf; then
        dnf install -y iproute
      elif have yum; then
        yum install -y iproute
      else
        die "找不到 dnf/yum，请手动安装 iproute。"
      fi
      ;;
    *)
      die "暂不自动安装此发行版的依赖。请手动安装 iproute/iproute2 后重试。"
      ;;
  esac

  have tc && have ip || die "iproute 安装后仍找不到 ip 或 tc。"
}

detect_wan() {
  local dev=""

  if have ip; then
    dev="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"

    if [[ -z "$dev" ]]; then
      dev="$(ip -6 route get 2606:4700:4700::1111 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"
    fi
  fi

  [[ -n "$dev" ]] || die "无法自动识别默认出口网卡。"
  printf '%s' "$dev"
}

valid_rate() {
  local value="$1"
  [[ "$value" =~ ^([0-9]+([.][0-9]+)?|[.][0-9]+)$ ]] || return 1
  awk -v n="$value" 'BEGIN { exit !(n > 0 && n <= 1000000) }'
}

read_state() {
  [[ -r "$STATE_FILE" ]] || return 1

  WAN="$(awk -F= '$1=="WAN"{print substr($0,index($0,"=")+1)}' "$STATE_FILE")"
  RATE="$(awk -F= '$1=="RATE"{print substr($0,index($0,"=")+1)}' "$STATE_FILE")"
  CREATED_INGRESS="$(awk -F= '$1=="CREATED_INGRESS"{print substr($0,index($0,"=")+1)}' "$STATE_FILE")"

  [[ -n "${WAN:-}" && -n "${RATE:-}" && -n "${CREATED_INGRESS:-}" ]]
}

write_state() {
  install -d -m 0755 "$STATE_DIR"
  umask 077

  cat > "${STATE_FILE}.tmp" <<EOF
WAN=${WAN}
RATE=${RATE}
CREATED_INGRESS=${CREATED_INGRESS}
EOF

  mv "${STATE_FILE}.tmp" "$STATE_FILE"
  chmod 0600 "$STATE_FILE"
}

check_root_qdisc_safe() {
  local root_kind

  root_kind="$(tc qdisc show dev "$WAN" | awk '$0 ~ / root / {print $2; exit}')"

  [[ -n "$root_kind" ]] || die "无法读取 ${WAN} 的 root qdisc；为避免破坏现有网络规则，停止。"

  case "$root_kind" in
    mq|fq_codel|fq|pfifo_fast|noqueue|pfifo|cake)
      ;;
    *)
      die "${WAN} 当前 root qdisc 是 '${root_kind}'。检测到非默认/未知规则，为避免覆盖现有 QoS，停止执行。"
      ;;
  esac
}

apply_rules() {
  local existing_ifb="no"

  [[ -n "${WAN:-}" && -n "${RATE:-}" ]] || die "内部配置不完整。"

  ip link show dev "$WAN" >/dev/null 2>&1 || die "网卡 ${WAN} 不存在。"

  modprobe sch_cake 2>/dev/null || true
  modprobe ifb 2>/dev/null || true

  if ip link show dev "$IFB" >/dev/null 2>&1; then
    existing_ifb="yes"
  else
    ip link add "$IFB" type ifb || die "无法创建 ${IFB}；内核可能不支持 IFB。"
  fi

  ip link set dev "$IFB" up

  tc qdisc replace dev "$WAN" root cake bandwidth "${RATE}mbit" besteffort

  if [[ "${CREATED_INGRESS}" == "yes" ]]; then
    tc qdisc add dev "$WAN" handle ffff: ingress 2>/dev/null || \
      tc qdisc show dev "$WAN" | grep -q ' ingress ' || die "无法创建 ingress qdisc。"
  fi

  tc filter replace dev "$WAN" parent ffff: protocol all pref "$FILTER_PREF" \
    u32 match u32 0 0 action mirred egress redirect dev "$IFB"

  tc qdisc replace dev "$IFB" root cake bandwidth "${RATE}mbit" ingress besteffort

  log "已应用：${WAN} 上传/出口 ${RATE} Mbps；下载/入口 ${RATE} Mbps。"
}

do_install() {
  need_root
  install_iproute

  local source
  source="$(readlink -f "${BASH_SOURCE[0]}")"
  install -D -m 0755 "$source" "$BIN"

  cat > "$UNIT_FILE" <<EOF
[Unit]
Description=Linux symmetric bandwidth limiter (tc/CAKE/IFB)
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=${BIN} apply
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload

  log "安装完成。命令：${BIN} set 23"
  log "首次设置限速后会自动启用开机恢复服务。"
}

do_set() {
  need_root
  install_iproute

  local input_rate="$1"

  valid_rate "$input_rate" || die "带宽必须是大于 0 的数字，例如 23、5.5。单位为 Mbps。"

  [[ "$input_rate" == .* ]] && input_rate="0${input_rate}"

  WAN="$(detect_wan)"
  RATE="$input_rate"
  CREATED_INGRESS="yes"

  if read_state; then
    local old_wan="$WAN"

    if [[ "$old_wan" == "$(detect_wan)" ]] && ip link show dev "$IFB" >/dev/null 2>&1; then
      WAN="$old_wan"
      CREATED_INGRESS="yes"
      write_state
      apply_rules
      systemctl enable limit-shaper.service >/dev/null
      systemctl restart limit-shaper.service
      log "限速已更新为 ${RATE} Mbps 双向。"
      return 0
    else
      do_remove
      WAN="$(detect_wan)"
      RATE="$input_rate"
      CREATED_INGRESS="yes"
    fi
  fi

  if tc qdisc show dev "$WAN" 2>/dev/null | grep -Eq ' (ingress|clsact)( |$)'; then
    die "${WAN} 已存在 ingress/clsact qdisc。为避免覆盖现有规则，停止执行。"
  fi

  check_root_qdisc_safe

  if ip link show dev "$IFB" >/dev/null 2>&1; then
    die "${IFB} 已存在，可能被其他工具使用。为避免冲突，停止执行。"
  fi

  ip link add "$IFB" type ifb 2>/dev/null || {
    modprobe ifb 2>/dev/null || true
    ip link add "$IFB" type ifb || die "无法创建 IFB 虚拟网卡；请检查内核模块支持。"
  }

  ip link set dev "$IFB" up

  tc qdisc add dev "$WAN" handle ffff: ingress || {
    ip link delete "$IFB" 2>/dev/null || true
    die "无法创建 ingress qdisc。"
  }

  write_state

  if ! apply_rules; then
    warn "配置失败，尝试清理本次创建的规则。"
    tc qdisc del dev "$WAN" root 2>/dev/null || true
    tc qdisc del dev "$WAN" ingress 2>/dev/null || true
    ip link delete "$IFB" 2>/dev/null || true
    rm -f "$STATE_FILE"
    exit 1
  fi

  systemctl enable limit-shaper.service >/dev/null
  systemctl restart limit-shaper.service

  log "开机自动恢复已启用。"
}

do_apply() {
  need_root
  install_iproute

  read_state || die "没有已保存的限速配置。请先运行：limit set 数值"

  modprobe sch_cake 2>/dev/null || true
  modprobe ifb 2>/dev/null || true

  ip link show dev "$WAN" >/dev/null 2>&1 || die "保存的网卡 ${WAN} 当前不存在。"

  ip link show dev "$IFB" >/dev/null 2>&1 || ip link add "$IFB" type ifb
  ip link set dev "$IFB" up

  if ! tc qdisc show dev "$WAN" | grep -q ' ingress '; then
    tc qdisc add dev "$WAN" handle ffff: ingress
  fi

  tc qdisc replace dev "$WAN" root cake bandwidth "${RATE}mbit" besteffort

  tc filter replace dev "$WAN" parent ffff: protocol all pref "$FILTER_PREF" \
    u32 match u32 0 0 action mirred egress redirect dev "$IFB"

  tc qdisc replace dev "$IFB" root cake bandwidth "${RATE}mbit" ingress besteffort

  log "开机恢复完成：${RATE} Mbps 双向。"
}

do_status() {
  need_root

  if ! read_state; then
    log "当前没有由本脚本保存的限速配置。"
    return 0
  fi

  printf '网卡：%s\n上传/出口上限：%s Mbps\n下载/入口上限：%s Mbps\n' "$WAN" "$RATE" "$RATE"

  echo
  tc -s qdisc show dev "$WAN" || true

  echo
  tc -s qdisc show dev "$IFB" || true

  systemctl is-enabled limit-shaper.service 2>/dev/null || true
}

do_remove() {
  need_root

  if ! read_state; then
    log "没有找到本脚本的配置。"
    return 0
  fi

  systemctl disable --now limit-shaper.service >/dev/null 2>&1 || true

  tc filter del dev "$WAN" parent ffff: pref "$FILTER_PREF" 2>/dev/null || true
  tc qdisc del dev "$IFB" root 2>/dev/null || true

  if [[ "$CREATED_INGRESS" == "yes" ]]; then
    tc qdisc del dev "$WAN" ingress 2>/dev/null || true
  fi

  tc qdisc del dev "$WAN" root 2>/dev/null || true
  ip link delete "$IFB" 2>/dev/null || true

  rm -f "$STATE_FILE"

  log "已取消本脚本的限速规则。网卡 root qdisc 已恢复为系统默认队列。"
  warn "如果设置限速前网卡使用过自定义 root qdisc/QoS，本脚本不会精确重建其原有参数；本脚本因此只允许接管常见默认 root qdisc。"
}

menu() {
  cat <<'EOF'
========================================
      Linux 整机双向带宽限制
========================================
1) 设置双向限速
2) 查看当前状态
3) 取消限速
4) 退出
EOF

  read -r -p "请选择 [1-4]: " choice

  case "$choice" in
    1)
      read -r -p "请输入上传和下载上限（Mbps，例如 23 或 12.5）: " value
      do_set "$value"
      ;;
    2) do_status ;;
    3) do_remove ;;
    4) exit 0 ;;
    *) die "无效选项。" ;;
  esac
}

main() {
  local cmd="${1:-menu}"

  case "$cmd" in
    install)
      do_install
      exec "$BIN" menu
      ;;
    set)
      [[ $# -eq 2 ]] || die "用法：limit set 数值（单位 Mbps）"
      do_set "$2"
      ;;
    status)
      do_status
      ;;
    remove)
      do_remove
      ;;
    apply)
      do_apply
      ;;
    menu)
      need_root
      menu
      ;;
    -h|--help|help)
      cat <<'EOF'
用法：
  limit install       安装命令及开机恢复服务
  limit set 23.5      设置整台服务器双向限速（Mbps）
  limit status        查看状态
  limit remove        取消本脚本限速
  limit               交互菜单

注意：上传/下载分别限制为输入值；所有服务器流量共享限额。
EOF
      ;;
    *)
      die "未知命令：$cmd。运行 limit help 查看用法。"
      ;;
  esac
}

main "$@"
