
#!/usr/bin/env bash
#
# xiansulimit.sh
# Linux whole-server symmetric bandwidth limiter
# Backend: tc + CAKE + IFB
#
# Usage:
#   limit install
#   limit set 23.5
#   limit status
#   limit remove
#   limit
#
set -Eeuo pipefail

APP="limit"
BIN="/usr/local/sbin/limit"
STATE_DIR="/etc/limit"
STATE_FILE="${STATE_DIR}/state"
UNIT_FILE="/etc/systemd/system/limit-shaper.service"
IFB="ifb-lim0"
FILTER_PREF="49152"

log()  { echo "[${APP}] $*"; }
warn() { echo "[${APP}] WARNING: $*" >&2; }
die()  { echo "[${APP}] ERROR: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

need_root() {
  [[ "$EUID" -eq 0 ]] || die "请使用 root 运行。"
}

install_iproute() {
  have tc && have ip && return 0

  [[ -r /etc/os-release ]] || die "无法识别系统。"
  . /etc/os-release

  log "正在安装 iproute..."

  case "${ID:-}" in
    ubuntu|debian)
      apt-get update
      DEBIAN_FRONTEND=noninteractive apt-get install -y iproute2
      ;;
    centos|rhel|rocky|almalinux|ol|fedora|amzn)
      if have dnf; then
        dnf install -y iproute
      elif have yum; then
        yum install -y iproute
      else
        die "找不到 dnf/yum。"
      fi
      ;;
    *)
      die "不支持自动安装此系统的 iproute。"
      ;;
  esac

  have tc && have ip || die "iproute 安装失败。"
}

check_modules() {
  modprobe ifb 2>/dev/null || true
  modprobe sch_cake 2>/dev/null || true

  tc qdisc add dev lo root cake bandwidth 1000mbit 2>/dev/null || {
    tc qdisc del dev lo root 2>/dev/null || true
    die "内核不支持 CAKE，请检查内核模块。"
  }

  tc qdisc del dev lo root 2>/dev/null || true

  ip link add "${IFB}" type ifb 2>/dev/null || {
    die "内核不支持 IFB，或 ${IFB} 已存在。"
  }

  ip link delete "${IFB}" 2>/dev/null || true
}

detect_wan() {
  local dev=""

  dev="$(ip -4 route get 1.1.1.1 2>/dev/null |
    awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"

  if [[ -z "$dev" ]]; then
    dev="$(ip -6 route get 2606:4700:4700::1111 2>/dev/null |
      awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"
  fi

  [[ -n "$dev" ]] || die "无法识别默认出口网卡。"
  echo "$dev"
}

valid_rate() {
  [[ "$1" =~ ^([0-9]+([.][0-9]+)?|[.][0-9]+)$ ]] || return 1
  awk -v n="$1" 'BEGIN {exit !(n>0 && n<=1000000)}'
}

read_state() {
  [[ -r "$STATE_FILE" ]] || return 1

  WAN="$(awk -F= '$1=="WAN"{print $2}' "$STATE_FILE")"
  RATE="$(awk -F= '$1=="RATE"{print $2}' "$STATE_FILE")"
  CREATED_INGRESS="$(awk -F= '$1=="CREATED_INGRESS"{print $2}' "$STATE_FILE")"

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

check_interface() {
  ip link show dev "$WAN" >/dev/null 2>&1 ||
    die "网卡 ${WAN} 不存在。"
}

check_safe_first_install() {
  local root_kind

  if ip link show dev "$IFB" >/dev/null 2>&1; then
    die "${IFB} 已存在，拒绝接管。"
  fi

  if tc qdisc show dev "$WAN" | grep -Eq ' (ingress|clsact)( |$)'; then
    die "${WAN} 已有 ingress/clsact 规则，拒绝接管。"
  fi

  root_kind="$(tc qdisc show dev "$WAN" |
    awk '$0 ~ / root / {print $2; exit}')"

  case "$root_kind" in
    fq_codel|fq|pfifo_fast|pfifo|noqueue|mq)
      ;;
    *)
      die "当前 root qdisc 为 ${root_kind:-unknown}，拒绝接管。"
      ;;
  esac
}

install_service() {
  cat > "$UNIT_FILE" <<EOF
[Unit]
Description=Linux bandwidth limiter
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
}

do_install() {
  need_root
  install_iproute

  local source
  source="$(readlink -f "${BASH_SOURCE[0]}")"

  install -D -m 0755 "$source" "$BIN"
  install -d -m 0755 "$STATE_DIR"

  install_service

  log "安装完成。"
  log "命令：limit set 23.5"
}

apply_rules() {
  check_interface

  ip link show dev "$IFB" >/dev/null 2>&1 ||
    ip link add "$IFB" type ifb

  ip link set dev "$IFB" up

  # VPS outbound traffic
  tc qdisc replace dev "$WAN" root cake \
    bandwidth "${RATE}mbit" besteffort

  # VPS inbound traffic -> IFB
  if ! tc qdisc show dev "$WAN" | grep -q ' ingress '; then
    tc qdisc add dev "$WAN" handle ffff: ingress
  fi

  tc filter replace dev "$WAN" parent ffff: protocol all \
    pref "$FILTER_PREF" u32 match u32 0 0 \
    action mirred egress redirect dev "$IFB"

  tc qdisc replace dev "$IFB" root cake \
    bandwidth "${RATE}mbit" ingress besteffort

  log "限速已应用：上传 ${RATE} Mbps / 下载 ${RATE} Mbps。"
}

do_set() {
  need_root
  install_iproute

  local input_rate="$1"
  valid_rate "$input_rate" ||
    die "请输入大于 0 的 Mbps 数值，例如 23 或 12.5。"

  [[ "$input_rate" == .* ]] && input_rate="0${input_rate}"

  local detected_wan
  detected_wan="$(detect_wan)"

  if read_state; then
    # Existing configuration: preserve old interface, update only the rate.
    [[ "$WAN" == "$detected_wan" ]] ||
      die "默认网卡发生变化，请先检查旧配置，不自动迁移规则。"

    check_interface

    [[ -d "/sys/class/net/${IFB}" ]] ||
      die "IFB 不存在，拒绝自动重建，请先检查网络规则。"

    RATE="$input_rate"
    write_state

    apply_rules

    systemctl enable limit-shaper.service >/dev/null
    log "限速更新完成：${RATE} Mbps 双向。"
    return 0
  fi

  WAN="$detected_wan"
  RATE="$input_rate"
  CREATED_INGRESS="yes"

  check_safe_first_install
  check_modules

  ip link add "$IFB" type ifb
  ip link set "$IFB" up

  if ! tc qdisc add dev "$WAN" handle ffff: ingress; then
    ip link delete "$IFB" 2>/dev/null || true
    die "无法创建 ingress qdisc。"
  fi

  write_state

  if ! apply_rules; then
    warn "规则应用失败。请检查 tc 状态，暂不自动删除未知规则。"
    exit 1
  fi

  systemctl enable limit-shaper.service >/dev/null
  log "开机自动恢复已启用。"
}

do_apply() {
  need_root
  install_iproute

  read_state || die "没有保存的限速配置。"

  modprobe ifb 2>/dev/null || true
  modprobe sch_cake 2>/dev/null || true

  check_interface

  if ! ip link show dev "$IFB" >/dev/null 2>&1; then
    ip link add "$IFB" type ifb
  fi

  ip link set "$IFB" up

  if ! tc qdisc show dev "$WAN" | grep -q ' ingress '; then
    tc qdisc add dev "$WAN" handle ffff: ingress
  fi

  apply_rules
}

do_status() {
  need_root

  if ! read_state; then
    log "当前没有已保存的限速配置。"
    return 0
  fi

  echo "================================"
  echo "网卡：${WAN}"
  echo "上传/出口上限：${RATE} Mbps"
  echo "下载/入口上限：${RATE} Mbps"
  echo "================================"

  tc -s qdisc show dev "$WAN" || true
  tc -s qdisc show dev "$IFB" || true

  systemctl is-enabled limit-shaper.service 2>/dev/null || true
}

do_remove() {
  need_root

  if ! read_state; then
    log "没有找到限速配置。"
    return 0
  fi

  # Check ownership before deleting anything.
  if ! tc qdisc show dev "$WAN" | grep -q ' cake '; then
    die "未检测到本脚本的 CAKE 队列，拒绝删除。"
  fi

  if ! tc filter show dev "$WAN" parent ffff: |
      grep -q "pref ${FILTER_PREF}"; then
    die "未检测到本脚本的入口过滤器，拒绝删除。"
  fi

  systemctl disable --now limit-shaper.service >/dev/null 2>&1 || true

  tc filter del dev "$WAN" parent ffff: pref "$FILTER_PREF"
  tc qdisc del dev "$IFB" root 2>/dev/null || true
  tc qdisc del dev "$WAN" ingress 2>/dev/null || true
  tc qdisc del dev "$WAN" root 2>/dev/null || true
  ip link delete "$IFB" 2>/dev/null || true

  rm -f "$STATE_FILE"

  log "本脚本限速规则已取消。"
  warn "原始默认 qdisc 将由内核恢复；自定义 qdisc 参数不会自动恢复。"
}

menu() {
  while true; do
    echo
    echo "========================================"
    echo "       Linux 整机双向带宽限制"
    echo "========================================"
    echo "1) 设置双向限速"
    echo "2) 查看当前状态"
    echo "3) 取消限速"
    echo "4) 退出"
    echo

    read -r -p "请选择 [1-4]: " choice

    case "$choice" in
      1)
        read -r -p "请输入上传和下载上限（Mbps）: " value
        do_set "$value"
        ;;
      2)
        do_status
        ;;
      3)
        read -r -p "确定取消限速？输入 yes 确认: " confirm
        [[ "$confirm" == "yes" ]] && do_remove
        ;;
      4)
        exit 0
        ;;
      *)
        echo "无效选项。"
        ;;
    esac
  done
}

main() {
  local cmd="${1:-menu}"

  case "$cmd" in
    install)
      do_install
      exec "$BIN" menu
      ;;
    set)
      [[ $# -eq 2 ]] || die "用法：limit set 23.5"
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
    help|-h|--help)
      echo "用法：limit install | set 23.5 | status | remove | menu"
      ;;
    *)
      die "未知命令：${cmd}"
      ;;
  esac
}

main "$@"
