#!/bin/bash
# ArgoSBX one-click auto deployment for the MRongM fork.
#
# Fresh VPS, one command:
#   bash <(curl -Ls https://raw.githubusercontent.com/MRongM/argosbx/main/auto.sh)
#
# Pure IPv6 VPS (no public IPv4): GitHub has no AAAA record, so the
# one-liner above cannot even download this script until DNS64/NAT64 is
# in place. Run this first, then the one-liner:
#   printf 'nameserver 2a00:1098:2b::1\nnameserver 2a00:1098:2c::1\n' > /etc/resolv.conf
# auto.sh also re-checks this itself before downloading argosbx.sh and
# the cores (set AGSBX_NO_NAT64=1 to opt out).
#
# Enables every protocol that does not need a fixed domain, including all
# five sing-box-yg protocols. Fixed-domain features stay off: Argo fixed
# tunnels, NaiveProxy and domain-certificate TLS modes.
#
# Options:
#   --force     remove an existing ArgoSBX install first, then deploy
#   --dry-run   print the plan and exit without changing the system
#
# Environment:
#   AGSBX_OFF=sopt,snpt   disable protocols by variable name
#   <var>=<port>          preset a protocol port (e.g. hypt=8443)
#   warp=<mode>           enable a WARP outbound mode (off by default)
#   AGSBX_ALLOW_NOSYSTEMD=1  allow the no-systemd fallback (containers)
#   AGSBX_NO_NAT64=1      do not write NAT64 DNS on pure-IPv6 hosts
#   AGSBX_USAGE=1         enable subscription usage accounting (monthly-usage)
#   AGSBX_TOTAL_BYTES=N   monthly quota in bytes shown as Subscription-Userinfo total
#   AGSBX_RESET_DAY=1-28  Beijing-time day each monthly period starts (default 1)
#   AGSBX_DISPLAY=cumulative  show all-time usage, no quota and no reset
#   AGSBX_INTERFACE=eth0  count whole-NIC traffic instead of proxy ports

set -o pipefail

AGSBX_HOME="${AGSBX_HOME:-$HOME/agsbx}"
FORCE=0
DRY_RUN=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    --dry-run) DRY_RUN=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

log() { echo "[agsbx-auto] $*"; }
die() { echo "[agsbx-auto] ERROR: $*" >&2; exit 1; }
warn() { echo "[agsbx-auto] WARN: $*" >&2; }

# var:portfile:transport:name
PROTOCOLS="
vlpt:port_vl_re:tcp:Vless-tcp-reality-vision-enc
vmpt:port_vm_ws:tcp:Vmess-ws
vwpt:port_vw:tcp:Vless-ws-vision-enc
hypt:port_hy2:udp:Hysteria2
tupt:port_tu:udp:Tuic-v5
xhpt:port_xh:tcp:Vless-xhttp-reality-vision-enc
vxpt:port_vx:tcp:Vless-xhttp-vision-enc
anpt:port_an:tcp:AnyTLS
arpt:port_ar:tcp:Any-reality
sspt:port_ss:tcp:Shadowsocks-2022
sopt:port_so:tcp:Socks5
xupt:port_xu:udp:Vless-xhttp-tls-udp
xcpt:port_xc:tcp:Vless-xhttp-tls-tcp
snpt:port_sn:tcp:Snell
"

is_off() {
  case ",${AGSBX_OFF:-}," in
    *",$1,"*) return 0 ;;
    *) return 1 ;;
  esac
}

systemd_ok() {
  [ "$EUID" -eq 0 ] && pidof systemd >/dev/null 2>&1
}

preflight() {
  case "$(uname -m)" in
    x86_64|amd64|aarch64|arm64) ;;
    *) die "unsupported architecture: $(uname -m)" ;;
  esac
  local missing=()
  for tool in curl openssl shuf ss; do
    command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
  done
  if [ "${#missing[@]}" -gt 0 ]; then
    if [ "$DRY_RUN" = "1" ]; then
      warn "missing commands (would install): ${missing[*]}"
    elif command -v apt-get >/dev/null 2>&1; then
      log "installing missing dependencies: ${missing[*]}"
      export DEBIAN_FRONTEND=noninteractive
      apt-get update >/dev/null 2>&1 && apt-get install -y curl openssl iproute2 iptables busybox cron procps ca-certificates >/dev/null 2>&1 || die "dependency installation failed"
    elif command -v apk >/dev/null 2>&1; then
      apk add --no-cache curl openssl iproute2 iptables busybox-extras cronie procps ca-certificates >/dev/null 2>&1 || die "dependency installation failed"
    else
      die "missing required commands: ${missing[*]}"
    fi
    for tool in curl openssl shuf ss; do
      command -v "$tool" >/dev/null 2>&1 || die "missing required command: $tool"
    done
  fi
  if ! systemd_ok && [ "${AGSBX_ALLOW_NOSYSTEMD:-}" != "1" ] && [ "$DRY_RUN" != "1" ]; then
    die "root + systemd required (set AGSBX_ALLOW_NOSYSTEMD=1 for containers)"
  fi
  if [ -e "$AGSBX_HOME/sing-box" ] || [ -e "$AGSBX_HOME/xray" ] || [ -e /etc/systemd/system/sb.service ]; then
    if [ "$DRY_RUN" = "1" ]; then
      warn "existing ArgoSBX install detected (dry run: continuing)"
    elif [ "$FORCE" != "1" ]; then
      die "existing ArgoSBX install detected; rerun with --force to replace it"
    else
      log "existing install detected, --force set: removing it first"
      run_script del || die "failed to remove existing install"
    fi
  fi
}

plan_vars() {
  local line var
  for line in $PROTOCOLS; do
    var="${line%%:*}"
    if is_off "$var"; then
      unset "$var"
      log "protocol $var disabled via AGSBX_OFF"
      continue
    fi
    if [ "$var" = "sopt" ] && [ "${AGSBX_SOCKS5:-}" != "1" ]; then
      unset sopt
      log "Socks5 disabled by default (plaintext protocol; set AGSBX_SOCKS5=1 to enable)"
      continue
    fi
    case "$var" in
      sspt|vwpt)
        if [ "${AGSBX_LEGACY:-}" != "1" ]; then
          unset "$var"
          log "protocol $var disabled by default (GFW-identifiable legacy protocol; set AGSBX_LEGACY=1 to enable)"
          continue
        fi
        ;;
    esac
    # argosbx enables a protocol when its port variable is set;
    # an empty value means a random port.
    [ -n "${!var+x}" ] || export "$var="
  done
  if [ -z "${uuid:-}" ]; then
    if [ -r /proc/sys/kernel/random/uuid ]; then
      uuid="$(cat /proc/sys/kernel/random/uuid)"
    else
      uuid="$(openssl rand -hex 16 | sed 's/\(........\)\(....\)\(....\)\(....\)\(............\)/\1-\2-\3-\4-\5/')"
    fi
    export uuid
  fi
  [ -n "${subid:-}" ] || export subid="$(openssl rand -hex 16)"
  export sub="${sub:-1}"
  export argo="${argo:-vmpt}"
  if [ "${AGSBX_NO_JUMP:-}" = "1" ]; then
    export hyjpt=""
  else
    export hyjpt="${hyjpt:-42000:42100}"
  fi
  unset nvpt agn agk
}

script_path() {
  if [ -n "${AGSBX_SCRIPT:-}" ]; then
    echo "$AGSBX_SCRIPT"
  elif [ -f "$(dirname "$0")/argosbx.sh" ]; then
    echo "$(dirname "$0")/argosbx.sh"
  elif [ -f "$HOME/agsbx.sh" ]; then
    echo "$HOME/agsbx.sh"
  else
    local tmp
    tmp="$(mktemp)"
    curl -fsSL "https://raw.githubusercontent.com/MRongM/argosbx/main/argosbx.sh" -o "$tmp" || die "failed to download argosbx.sh"
    echo "$tmp"
  fi
}

run_script() {
  local script
  script="$(script_path)"
  bash "$script" "$@"
}

backup_nat_rules() {
  NAT_BACKUP=""
  [ "$EUID" -eq 0 ] || return 0
  local fw
  for fw in iptables ip6tables; do
    command -v "$fw" >/dev/null 2>&1 || continue
    [ -n "$NAT_BACKUP" ] || NAT_BACKUP="$(mktemp)"
    "$fw" -t nat -S PREROUTING 2>/dev/null | grep '^-A PREROUTING' | sed "s/^/$fw /" >> "$NAT_BACKUP" || true
  done
}

restore_nat_rules() {
  [ -n "${NAT_BACKUP:-}" ] && [ -f "$NAT_BACKUP" ] || return 0
  local fw rule spec
  while IFS= read -r fw rule; do
    [ -n "$fw" ] && [ -n "$rule" ] || continue
    spec="${rule#-A PREROUTING }"
    # shellcheck disable=SC2086
    "$fw" -t nat -C PREROUTING $spec 2>/dev/null || "$fw" -t nat -A PREROUTING $spec 2>/dev/null || warn "failed to restore NAT rule: $fw $rule"
  done < "$NAT_BACKUP"
  rm -f "$NAT_BACKUP"
}

# On a pure-IPv6 host every GitHub download below (argosbx.sh, sing-box,
# xray, cloudflared) fails: github.com / raw.githubusercontent.com have
# no AAAA record. Point DNS at a public DNS64/NAT64 resolver first so
# IPv4-only hosts become reachable over NAT64. argosbx.sh does the same
# later, but by then the downloads it needs have already happened.
ensure_nat64_dns() {
  [ "$DRY_RUN" = "1" ] && return 0
  [ "${AGSBX_NO_NAT64:-}" = "1" ] && return 0
  command -v curl >/dev/null 2>&1 || return 0
  local v4 v6 resolv="${AGSBX_RESOLV_CONF:-/etc/resolv.conf}"
  v4="$(curl -s4m5 -k https://icanhazip.com 2>/dev/null)"
  [ -n "$v4" ] && return 0
  v6="$(curl -s6m5 -k https://icanhazip.com 2>/dev/null)"
  [ -n "$v6" ] || return 0
  if grep -q '2a00:1098' "$resolv" 2>/dev/null; then
    log "pure IPv6 host, NAT64 DNS already configured"
    return 0
  fi
  log "pure IPv6 host detected, writing NAT64 DNS to $resolv"
  [ -f "$resolv.agsbx-backup" ] || cp "$resolv" "$resolv.agsbx-backup" 2>/dev/null || true
  printf 'nameserver 2a00:1098:2b::1\nnameserver 2a00:1098:2c::1\n' > "$resolv" \
    || warn "could not write NAT64 DNS to $resolv; GitHub downloads may fail"
}

run_install() {
  mkdir -p "$AGSBX_HOME"
  log "installing ArgoSBX with all non-fixed-domain protocols"
  run_script 2>&1 | tee "$AGSBX_HOME/auto-install.log" || die "argosbx install failed, see $AGSBX_HOME/auto-install.log"
  [ -e "$AGSBX_HOME/sing-box" ] || die "sing-box binary missing after install"
  [ -e "$AGSBX_HOME/xray" ] || die "xray binary missing after install"
  [ -s "$AGSBX_HOME/sb.json" ] || die "sb.json missing after install"
  [ -s "$AGSBX_HOME/xr.json" ] || die "xr.json missing after install"
}

post_bbr() {
  if sysctl -w net.core.default_qdisc=fq >/dev/null 2>&1 && sysctl -w net.ipv4.tcp_congestion_control=bbr >/dev/null 2>&1; then
    mkdir -p /etc/sysctl.d 2>/dev/null || true
    printf '%s\n' 'net.core.default_qdisc=fq' 'net.ipv4.tcp_congestion_control=bbr' > /etc/sysctl.d/99-agsbx.conf 2>/dev/null || true
    log "BBR enabled"
  else
    warn "could not enable BBR (kernel or container restriction)"
  fi
}

post_udp_forward() {
  local tu_port hy_port fw restore="$AGSBX_HOME/restore-udp-forward.sh"
  hy_port="$(cat "$AGSBX_HOME/port_hy2" 2>/dev/null)"
  tu_port="$(cat "$AGSBX_HOME/port_tu" 2>/dev/null)"
  printf '%s\n' '#!/bin/sh' 'set -e' > "$restore" || return 0
  for fw in iptables ip6tables; do
    command -v "$fw" >/dev/null 2>&1 || continue
    if [ -n "$hy_port" ]; then
      "$fw" -t nat -C PREROUTING -p udp --dport 42000:42100 -j DNAT --to-destination ":$hy_port" 2>/dev/null || \
        "$fw" -t nat -A PREROUTING -p udp --dport 42000:42100 -j DNAT --to-destination ":$hy_port" 2>/dev/null || warn "$fw Hysteria2 forwarding failed"
      printf '%s\n' "$fw -t nat -C PREROUTING -p udp --dport 42000:42100 -j DNAT --to-destination :$hy_port 2>/dev/null || $fw -t nat -A PREROUTING -p udp --dport 42000:42100 -j DNAT --to-destination :$hy_port" >> "$restore"
    fi
    if [ -n "$tu_port" ]; then
      "$fw" -t nat -C PREROUTING -p udp --dport 54000:54100 -j DNAT --to-destination ":$tu_port" 2>/dev/null || \
        "$fw" -t nat -A PREROUTING -p udp --dport 54000:54100 -j DNAT --to-destination ":$tu_port" 2>/dev/null || warn "$fw Tuic forwarding failed"
      printf '%s\n' "$fw -t nat -C PREROUTING -p udp --dport 54000:54100 -j DNAT --to-destination :$tu_port 2>/dev/null || $fw -t nat -A PREROUTING -p udp --dport 54000:54100 -j DNAT --to-destination :$tu_port" >> "$restore"
    fi
  done
  chmod 700 "$restore" 2>/dev/null || true
  if systemd_ok; then
    cat > /etc/systemd/system/agsbx-udp-forward.service <<EOF
[Unit]
Description=Restore ArgoSBX UDP port forwarding
After=network-pre.target
Before=sb.service xr.service
[Service]
Type=oneshot
ExecStart=$restore
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl enable agsbx-udp-forward.service >/dev/null 2>&1 || true
  fi
  command -v netfilter-persistent >/dev/null 2>&1 && netfilter-persistent save >/dev/null 2>&1 || true
}

post_firewall() {
  # Both stacks: on a pure-IPv6 host iptables rules never match, so the
  # argo port would stay reachable over IPv6 without ip6tables.
  local fw line var portfile transport port proto subport applied=0
  subport="$(cat "$AGSBX_HOME/subport.log" 2>/dev/null)"
  for fw in iptables ip6tables; do
    command -v "$fw" >/dev/null 2>&1 || continue
    applied=1
    for line in $PROTOCOLS; do
      var="${line%%:*}"; is_off "$var" && continue
      portfile="$(echo "$line" | cut -d: -f2)"
      transport="$(echo "$line" | cut -d: -f3)"
      port="$(cat "$AGSBX_HOME/$portfile" 2>/dev/null)"
      [ -n "$port" ] || continue
      proto=tcp; [ "$transport" = "udp" ] && proto=udp
      if [ "$var" = "${argo:-}" ]; then
        "$fw" -C INPUT ! -i lo -p "$proto" --dport "$port" -j DROP 2>/dev/null || \
          "$fw" -I INPUT ! -i lo -p "$proto" --dport "$port" -j DROP 2>/dev/null || warn "could not close argo port $proto/$port ($fw)"
        continue
      fi
      "$fw" -C INPUT -p "$proto" --dport "$port" -j ACCEPT 2>/dev/null || \
        "$fw" -A INPUT -p "$proto" --dport "$port" -j ACCEPT 2>/dev/null || warn "could not open $proto/$port ($fw)"
    done
    if [ -n "$subport" ]; then
      "$fw" -C INPUT -p tcp --dport "$subport" -j ACCEPT 2>/dev/null || \
        "$fw" -A INPUT -p tcp --dport "$subport" -j ACCEPT 2>/dev/null || warn "could not open subscription port $subport ($fw)"
    fi
  done
  [ "$applied" = "1" ] || warn "iptables/ip6tables not available; open the protocol ports in your cloud firewall"
  command -v netfilter-persistent >/dev/null 2>&1 && netfilter-persistent save >/dev/null 2>&1 || true
}

post_subscription_systemd() {
  systemd_ok || return 0
  local subport busybox
  subport="$(cat "$AGSBX_HOME/subport.log" 2>/dev/null)"
  [ -n "$subport" ] || return 0
  busybox="$(command -v busybox)" || return 0
  pkill -f "$HOME/websbx" >/dev/null 2>&1 || true
  cat > /etc/systemd/system/agsbx-subscription.service <<EOF
[Unit]
Description=ArgoSBX subscription HTTP service
After=network-online.target sb.service xr.service
[Service]
Type=simple
ExecStart=$busybox httpd -f -p $subport -h $HOME/websbx
Restart=on-failure
RestartSec=5
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl enable --now agsbx-subscription.service >/dev/null 2>&1 || warn "subscription service failed to start"
}

argo_domain() {
  grep -aoE 'https://[a-zA-Z0-9-]+\.trycloudflare\.com' "$AGSBX_HOME/argo.log" 2>/dev/null | tail -1 | sed 's|https://||'
}

usage_enabled() {
  [ "${AGSBX_USAGE:-}" = "1" ] || [ -n "${AGSBX_TOTAL_BYTES:-}" ] || \
    [ -n "${AGSBX_RESET_DAY:-}" ] || [ -n "${AGSBX_DISPLAY:-}" ] || \
    [ -n "${AGSBX_INTERFACE:-}" ]
}

validate_usage() {
  usage_enabled || return 0
  case "${AGSBX_TOTAL_BYTES:-0}" in *[!0-9]*|"") die "AGSBX_TOTAL_BYTES must be a nonnegative byte count" ;; esac
  case "${AGSBX_RESET_DAY:-1}" in *[!0-9]*|"") die "AGSBX_RESET_DAY must be between 1 and 28" ;; esac
  if [ "${AGSBX_RESET_DAY:-1}" -lt 1 ] || [ "${AGSBX_RESET_DAY:-1}" -gt 28 ]; then
    die "AGSBX_RESET_DAY must be between 1 and 28"
  fi
  case "${AGSBX_DISPLAY:-monthly}" in monthly|cumulative) ;; *) die "AGSBX_DISPLAY must be monthly or cumulative" ;; esac
  if [ "${AGSBX_DISPLAY:-monthly}" = "cumulative" ] && [ "${AGSBX_TOTAL_BYTES:-0}" != "0" ]; then
    die "cumulative display has no quota; do not combine it with AGSBX_TOTAL_BYTES"
  fi
}

# Optional subscription usage accounting (monthly-usage component, same config
# style as sing-box-yg): writes /etc/proxy-monthly/argosbx.conf and replaces
# the BusyBox subscription httpd with proxy-monthly-subscription@argosbx,
# keeping the subscription port, token and URLs unchanged.
post_usage() {
  usage_enabled || return 0
  systemd_ok || { warn "usage accounting needs systemd; keeping BusyBox subscription"; return 0; }
  local src_dir="" file
  if [ -f "$(dirname "$0")/monthly-usage/proxy_monthly.py" ]; then
    src_dir="$(dirname "$0")/monthly-usage"
  else
    src_dir="$(mktemp -d)"
    for file in proxy_monthly.py proxy-monthly-track@.service proxy-monthly-subscription@.service; do
      curl -fsSL "https://raw.githubusercontent.com/MRongM/argosbx/main/monthly-usage/$file" \
        -o "$src_dir/$file" || { warn "could not download monthly-usage/$file; keeping BusyBox subscription"; return 0; }
    done
  fi
  install -d -m 0755 /usr/local/lib/proxy-monthly /etc/proxy-monthly || return 0
  install -m 0644 "$src_dir/proxy_monthly.py" /usr/local/lib/proxy-monthly/ || return 0
  install -m 0644 "$src_dir/proxy-monthly-track@.service" \
    "$src_dir/proxy-monthly-subscription@.service" /etc/systemd/system/ || return 0
  local tcp_ports="" udp_ports="" portfile port
  if [ -z "${AGSBX_INTERFACE:-}" ]; then
    for portfile in port_vl_re port_vm_ws port_vw port_xh port_vx port_an port_ar port_ss port_so port_xc port_sn; do
      port="$(cat "$AGSBX_HOME/$portfile" 2>/dev/null)"
      [ -n "$port" ] && tcp_ports="${tcp_ports:+$tcp_ports,}$port"
    done
    for portfile in port_hy2 port_tu port_xu; do
      port="$(cat "$AGSBX_HOME/$portfile" 2>/dev/null)"
      [ -n "$port" ] && udp_ports="${udp_ports:+$udp_ports,}$port"
    done
  fi
  [ -f /etc/proxy-monthly/argosbx.conf ] && \
    cp -a /etc/proxy-monthly/argosbx.conf "/etc/proxy-monthly/argosbx.conf.bak-$(date +%Y%m%d%H%M%S)"
  {
    echo "PROXY_CONFIG_DIR=$AGSBX_HOME"
    echo "PROXY_BIND=${AGSBX_USAGE_BIND:-::}"
    [ -n "${AGSBX_INTERFACE:-}" ] && echo "PROXY_INTERFACE=$AGSBX_INTERFACE"
    [ -n "$tcp_ports" ] && echo "PROXY_TCP=$tcp_ports"
    [ -n "$udp_ports" ] && echo "PROXY_UDP=$udp_ports"
    echo "PROXY_BACKEND=${AGSBX_USAGE_BACKEND:-auto}"
    echo "PROXY_FAMILY=both"
    echo "PROXY_TOTAL_BYTES=${AGSBX_TOTAL_BYTES:-0}"
    echo "PROXY_RESET_DAY=${AGSBX_RESET_DAY:-1}"
    echo "PROXY_DISPLAY=${AGSBX_DISPLAY:-monthly}"
  } > /etc/proxy-monthly/argosbx.conf
  chmod 0640 /etc/proxy-monthly/argosbx.conf
  systemctl daemon-reload >/dev/null 2>&1 || true
  if ! systemctl enable --now proxy-monthly-track@argosbx.service >/dev/null 2>&1; then
    warn "usage track service failed to start; keeping BusyBox subscription"
    return 0
  fi
  systemctl disable --now agsbx-subscription.service >/dev/null 2>&1 || true
  if systemctl enable --now proxy-monthly-subscription@argosbx.service >/dev/null 2>&1; then
    log "usage accounting enabled: total=${AGSBX_TOTAL_BYTES:-0} reset_day=${AGSBX_RESET_DAY:-1} display=${AGSBX_DISPLAY:-monthly}"
  else
    warn "usage subscription service failed; restoring BusyBox subscription"
    systemctl disable --now proxy-monthly-subscription@argosbx.service >/dev/null 2>&1 || true
    systemctl enable --now agsbx-subscription.service >/dev/null 2>&1 || true
  fi
}

post_argo_systemd() {
  systemd_ok || return 0
  [ -e "$AGSBX_HOME/cloudflared" ] || return 0
  local argoport
  argoport="$(cat "$AGSBX_HOME/argoport.log" 2>/dev/null)"
  [ -n "$argoport" ] || return 0
  mkdir -p /usr/local/lib/agsbx-auto
  cat > /usr/local/lib/agsbx-auto/run-argo.sh <<EOF
#!/bin/bash
: > "$AGSBX_HOME/argo.log"
"$AGSBX_HOME/cloudflared" tunnel --url http://localhost:$argoport --edge-ip-version auto --no-autoupdate --protocol http2 > "$AGSBX_HOME/argo.log" 2>&1 &
tunnel_pid=\$!
trap 'kill -TERM "\$tunnel_pid" 2>/dev/null || true' EXIT
trap 'exit 143' TERM INT
for i in \$(seq 1 60); do
  domain=\$(grep -aoE 'https://[a-zA-Z0-9-]+\.trycloudflare\.com' "$AGSBX_HOME/argo.log" 2>/dev/null | tail -1 | sed 's|https://||')
  if [ -n "\$domain" ]; then
    bash "$HOME/bin/agsbx" list >/dev/null 2>&1 || true
    echo "\$domain" > "$AGSBX_HOME/argo.ready"
    break
  fi
  sleep 2
done
wait "\$tunnel_pid"
EOF
  chmod 700 /usr/local/lib/agsbx-auto/run-argo.sh
  pkill -f "$AGSBX_HOME/cloudflared tunnel --url" >/dev/null 2>&1 || true
  sleep 1
  cat > /etc/systemd/system/agsbx-argo.service <<EOF
[Unit]
Description=ArgoSBX temporary Argo tunnel
After=network-online.target sb.service xr.service
[Service]
Type=simple
ExecStart=/bin/bash /usr/local/lib/agsbx-auto/run-argo.sh
Restart=on-failure
RestartSec=5
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl enable --now agsbx-argo.service >/dev/null 2>&1 || warn "argo service failed to start"
}

check_listener() {
  local transport="$1" port="$2" attempt flag
  flag=-lnt; [ "$transport" = "udp" ] && flag=-lnu
  for attempt in $(seq 1 15); do
    ss "$flag" 2>/dev/null | awk '{print $4}' | grep -qE "(^|:)$port$" && return 0
    sleep 1
  done
  return 1
}

verify_all() {
  log "verifying deployment"
  "$AGSBX_HOME/sing-box" check -c "$AGSBX_HOME/sb.json" >/dev/null 2>&1 || die "sing-box config check failed"
  "$AGSBX_HOME/xray" run -test -c "$AGSBX_HOME/xr.json" >/dev/null 2>&1 || die "xray config check failed"
  local line var portfile transport name port failed=0
  for line in $PROTOCOLS; do
    var="${line%%:*}"; is_off "$var" && continue
    [ -z "${!var+x}" ] && continue
    portfile="$(echo "$line" | cut -d: -f2)"
    transport="$(echo "$line" | cut -d: -f3)"
    name="$(echo "$line" | cut -d: -f4)"
    port="$(cat "$AGSBX_HOME/$portfile" 2>/dev/null)"
    if [ -z "$port" ]; then
      warn "$name has no port file"
      failed=1
      continue
    fi
    if check_listener "$transport" "$port"; then
      log "ok $name $transport/$port"
    else
      warn "$name $transport/$port not listening"
      failed=1
    fi
  done
  [ "$failed" = "0" ] || die "some protocol ports are not listening"
  local subport subtoken
  subport="$(cat "$AGSBX_HOME/subport.log" 2>/dev/null)"
  subtoken="$(cat "$AGSBX_HOME/subtoken.log" 2>/dev/null)"
  if [ -n "$subport" ] && [ -n "$subtoken" ]; then
    curl -fsS --max-time 5 "http://127.0.0.1:$subport/$subtoken/clmi.yaml" 2>/dev/null | cmp -s - "$AGSBX_HOME/clmi.yaml" || die "subscription HTTP content does not match local file"
    log "ok subscription http"
  fi
  local domain attempt
  for attempt in $(seq 1 30); do
    domain="$(argo_domain)"
    [ -n "$domain" ] && break
    sleep 2
  done
  [ -n "$domain" ] || die "argo temporary tunnel domain not ready, see $AGSBX_HOME/argo.log"
  bash "$HOME/bin/agsbx" list >/dev/null 2>&1 || true
  grep -q "$domain" "$AGSBX_HOME/jhsub.txt" 2>/dev/null || grep -q "$domain" "$AGSBX_HOME/clmi.yaml" 2>/dev/null || die "argo domain not present in subscription"
  log "ok argo tunnel $domain"
}

print_result() {
  local ip subport subtoken
  # server_ip.log already carries [brackets] for IPv6; keep them, the
  # subscription URL is invalid without them.
  ip="$(cat "$AGSBX_HOME/server_ip.log" 2>/dev/null)"
  if [ -z "$ip" ]; then
    ip="$(curl -s4m5 -k https://icanhazip.com 2>/dev/null)"
    if [ -z "$ip" ]; then
      ip="$(curl -s6m5 -k https://icanhazip.com 2>/dev/null)"
      [ -n "$ip" ] && ip="[$ip]"
    fi
  fi
  subport="$(cat "$AGSBX_HOME/subport.log" 2>/dev/null)"
  subtoken="$(cat "$AGSBX_HOME/subtoken.log" 2>/dev/null)"
  echo "=================================================="
  echo "ArgoSBX auto deployment complete"
  echo "Clash/Mihomo subscription: http://$ip:$subport/$subtoken/clmi.yaml"
  echo "Sing-box subscription:     http://$ip:$subport/$subtoken/sbox.json"
  echo "Aggregate subscription:    http://$ip:$subport/$subtoken/jhsub.txt"
  echo "Node details: agsbx list"
  echo "=================================================="
}

main() {
  # Before preflight too: --force removal may download argosbx.sh.
  # No-op until curl exists; called again before run_install.
  ensure_nat64_dns
  backup_nat_rules
  preflight
  validate_usage
  plan_vars
  if [ "$DRY_RUN" = "1" ]; then
    log "dry run plan:"
    local line var
    for line in $PROTOCOLS; do
      var="${line%%:*}"
      [ -z "${!var+x}" ] && echo "  off $line" || echo "  on  $line port=${!var:-random}"
    done
    echo "  argo=$argo hyjpt=$hyjpt sub=$sub"
    if usage_enabled; then
      echo "  usage=on total=${AGSBX_TOTAL_BYTES:-0} reset_day=${AGSBX_RESET_DAY:-1} display=${AGSBX_DISPLAY:-monthly} interface=${AGSBX_INTERFACE:-proxy-ports}"
    else
      echo "  usage=off"
    fi
    return 0
  fi
  ensure_nat64_dns
  run_install
  restore_nat_rules
  post_bbr
  [ "${AGSBX_NO_JUMP:-}" = "1" ] || post_udp_forward
  post_firewall
  post_subscription_systemd
  post_usage
  post_argo_systemd
  verify_all
  print_result
}

main "$@"
