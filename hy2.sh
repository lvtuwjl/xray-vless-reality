#!/usr/bin/env bash
# Hysteria 2 独立一键安装 / 卸载脚本 (可与 Xray REALITY TCP 443 零冲突共存)
sleep 1

echo -e "  _   _           _            _         ____  \n | | | |_   _ ___| |_ ___ _ __(_) __ _  |___ \\ \n | |_| | | | / __| __/ _ \\ '__| |/ _\` |   __) |\n |  _  | |_| \\__ \\ ||  __/ |  | | (_| |  / __/ \n |_| |_|\\__, |___/\\__\\___|_|  |_|\\__,_| |_____|\n        |___/                                  "

red='\e[91m'
green='\e[92m'
yellow='\e[93m'
magenta='\e[95m'
cyan='\e[96m'
none='\e[0m'

error() {
    echo -e "\n$red 输入错误! $none\n"
}

warn() {
    echo -e "\n$yellow $1 $none\n"
}

pause() {
    read -rsp "$(echo -e "按 $green Enter 回车键 $none 继续....或按 $red Ctrl + C $none 取消.")" -d $'\n'
    echo
}

require_root() {
    if [[ $EUID -ne 0 ]]; then
        warn "请使用 root 用户或 sudo 运行此脚本! 例如先执行 sudo -i 后再运行."
        exit 1
    fi
}

normalize_domain() {
    local d="$1"
    d="${d#https://}"
    d="${d#http://}"
    d="${d%%/*}"
    d="${d%%:*}"
    printf '%s' "${d,,}"
}

# 生成纯字母数字高强度密码 (24 位, 避免 URL 特殊字符编码与 pipefail SIGPIPE 问题)
generate_password() {
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -base64 18 | tr '+/=' 'AbC' | tr -d '\n'
    else
        od -An -tx1 -N12 /dev/urandom | tr -d ' \n'
    fi
}

# 校验单端口 (443)、端口范围 (30000-40000) 或逗号组合多端口 (443,30000-40000)
validate_port_spec() {
    local spec="$1"
    [[ -n "$spec" ]] || return 1
    # 拒绝首尾逗号或连续逗号
    [[ "$spec" == ,* || "$spec" == *, || "$spec" == *,,* ]] && return 1
    local IFS=','
    local -a parts
    local part start end
    read -ra parts <<< "$spec"
    for part in "${parts[@]}"; do
        if [[ "$part" =~ ^[0-9]+$ ]]; then
            (( part >= 1 && part <= 65535 )) || return 1
        elif [[ "$part" =~ ^([0-9]+)-([0-9]+)$ ]]; then
            start="${BASH_REMATCH[1]}"
            end="${BASH_REMATCH[2]}"
            (( start >= 1 && end <= 65535 && start < end )) || return 1
        else
            return 1
        fi
    done
    return 0
}

# 若本机已安装 Xray REALITY, 尝试读取其当前 SNI 作为默认伪装目标; 否则默认 rust-lang.org
detect_default_sni() {
    local sni=""
    if [[ -f /usr/local/etc/xray/config.json ]] && command -v jq >/dev/null 2>&1; then
        sni=$(jq -r '[.inbounds[] | select(.streamSettings.security == "reality")][0].streamSettings.realitySettings.serverNames[0] // empty' /usr/local/etc/xray/config.json 2>/dev/null || true)
    fi
    if [[ -n "$sni" && "$sni" != *microsoft* && "$sni" != *apple* && "$sni" != *icloud* ]]; then
        printf '%s' "$sni"
    else
        printf '%s' "rust-lang.org"
    fi
}

# 生成 ECDSA P-256 自签证书 (带 SAN 扩展, 有效期 10 年) 并设置 hysteria 用户可读权限
generate_self_signed_cert() {
    local cert_dir="$1"
    local sni="$2"
    mkdir -p "$cert_dir"
    openssl ecparam -name prime256v1 -genkey -noout -out "${cert_dir}/server.key" >/dev/null 2>&1
    openssl req -new -x509 -days 3650 \
        -key "${cert_dir}/server.key" \
        -out "${cert_dir}/server.crt" \
        -subj "/CN=${sni}" \
        -addext "subjectAltName=DNS:${sni}" >/dev/null 2>&1
    chmod 644 "${cert_dir}/server.crt"
    if id hysteria >/dev/null 2>&1; then
        chown root:hysteria "${cert_dir}/server.key" "${cert_dir}/server.crt"
        chmod 640 "${cert_dir}/server.key"
    else
        chmod 600 "${cert_dir}/server.key"
    fi
}

get_cert_sha256() {
    local cert_file="$1"
    openssl x509 -noout -fingerprint -sha256 -in "$cert_file" 2>/dev/null \
        | sed -n 's/^.*=//p' | tr -d ':' | tr '[:upper:]' '[:lower:]'
}

# 校验并标准化 ACME CA 名称 (letsencrypt / zerossl)
normalize_acme_ca() {
    case "${1,,}" in
        ""|letsencrypt|le)
            printf '%s' "letsencrypt"
            ;;
        zerossl|zero)
            printf '%s' "zerossl"
            ;;
        *)
            return 1
            ;;
    esac
}

# 渲染 /etc/hysteria/config.yaml
# 参数: $1=config_path $2=port_spec $3=cert_mode(self|acme) $4=domain_or_sni $5=acme_email $6=password $7=cert_dir $8=acme_ca(letsencrypt|zerossl)
write_hy2_config() {
    local config_path="$1"
    local port_spec="$2"
    local cert_mode="$3"
    local domain_or_sni="$4"
    local acme_email="$5"
    local password="$6"
    local cert_dir="$7"
    local acme_ca="${8:-letsencrypt}"

    mkdir -p "$(dirname "$config_path")"

    if [[ "$cert_mode" == "acme" ]]; then
        cat > "$config_path" <<EOF
listen: :${port_spec}

acme:
  domains:
    - ${domain_or_sni}
  email: ${acme_email}
  ca: ${acme_ca}
  type: http

auth:
  type: password
  password: ${password}

masquerade:
  type: proxy
  proxy:
    url: https://rust-lang.org/
    rewriteHost: true

acl:
  rules:
    - outbound: reject
      match: cidr("127.0.0.0/8") || cidr("10.0.0.0/8") || cidr("172.16.0.0/12") || cidr("192.168.0.0/16") || cidr("169.254.0.0/16") || cidr("100.64.0.0/10") || cidr("::1/128") || cidr("fc00::/7") || cidr("fe80::/10")
    - outbound: direct
EOF
    else
        cat > "$config_path" <<EOF
listen: :${port_spec}

tls:
  cert: ${cert_dir}/server.crt
  key: ${cert_dir}/server.key

auth:
  type: password
  password: ${password}

masquerade:
  type: proxy
  proxy:
    url: https://${domain_or_sni}/
    rewriteHost: true

acl:
  rules:
    - outbound: reject
      match: cidr("127.0.0.0/8") || cidr("10.0.0.0/8") || cidr("172.16.0.0/12") || cidr("192.168.0.0/16") || cidr("169.254.0.0/16") || cidr("100.64.0.0/10") || cidr("::1/128") || cidr("fc00::/7") || cidr("fe80::/10")
    - outbound: direct
EOF
    fi

    if id hysteria >/dev/null 2>&1; then
        chown root:hysteria "$config_path"
        chmod 640 "$config_path"
    else
        chmod 600 "$config_path"
    fi
}

# 等待 hysteria-server.service 启动就绪 (支持 ACME 证书签发耗时)
# 参数: $1=start_epoch $2=max_wait_sec
wait_for_hy2_start() {
    local start_epoch="$1"
    local max_wait="${2:-10}"
    local elapsed=0

    while (( elapsed < max_wait )); do
        if ! systemctl is-active --quiet hysteria-server.service; then
            return 1
        fi
        if journalctl -u hysteria-server.service --since "@${start_epoch}" --no-pager 2>/dev/null | grep -q "server up and running"; then
            return 0
        fi
        sleep 1
        elapsed=$((elapsed + 1))
    done

    systemctl is-active --quiet hysteria-server.service
}

# 生成标准 Hysteria 2 分享链接
build_hy2_url() {
    local password="$1"
    local host_part="$2"
    local port_spec="$3"
    local cert_mode="$4"
    local domain_or_sni="$5"
    local tag_label="$6"

    if [[ "$cert_mode" == "acme" ]]; then
        printf 'hysteria2://%s@%s:%s/?sni=%s#HY2_%s' "$password" "$domain_or_sni" "$port_spec" "$domain_or_sni" "$tag_label"
    else
        printf 'hysteria2://%s@%s:%s/?insecure=1&sni=%s#HY2_%s' "$password" "$host_part" "$port_spec" "$domain_or_sni" "$tag_label"
    fi
}

uninstall_hy2() {
    require_root
    echo
    echo -e "$yellow即将彻底卸载 Hysteria 2 及本脚本生成的全部配置 (不会影响 Xray):$none"
    echo "  - 停止并禁用 hysteria-server.service"
    echo "  - 移除 /usr/local/bin/hysteria、/etc/hysteria、/var/lib/hysteria"
    echo "  - 移除 systemd 服务文件与专用系统用户/组 hysteria"
    echo "  - 移除 UDP 缓冲区配置 (/etc/sysctl.d/99-hy2-udp.conf) 与节点文件 (~/_hy2_url_)"
    echo "----------------------------------------------------------------"
    if [[ "$1" != "-y" && "$1" != "--yes" ]]; then
        pause
    fi

    echo
    echo -e "$yellow正在停止 Hysteria 2 服务与进程...$none"
    if command -v systemctl >/dev/null 2>&1; then
        systemctl stop hysteria-server.service 2>/dev/null || true
        systemctl disable hysteria-server.service 2>/dev/null || true
        systemctl stop 'hysteria-server@*.service' 2>/dev/null || true
        systemctl disable 'hysteria-server@*.service' 2>/dev/null || true
    fi
    pkill -x hysteria 2>/dev/null || true

    echo -e "$yellow正在调用 Hysteria 2 官方卸载脚本 (--remove)...$none"
    if command -v curl >/dev/null 2>&1; then
        bash <(curl -fsSL https://get.hy2.sh/) --remove 2>/dev/null || true
    fi

    echo -e "$yellow正在清理残留配置、证书、UDP 调优与节点文件...$none"
    rm -rf \
        /usr/local/bin/hysteria \
        /etc/hysteria \
        /var/lib/hysteria \
        /etc/systemd/system/hysteria-server.service \
        /etc/systemd/system/hysteria-server@.service \
        /etc/systemd/system/multi-user.target.wants/hysteria-server.service \
        /etc/systemd/system/multi-user.target.wants/hysteria-server@*.service \
        /etc/sysctl.d/99-hy2-udp.conf \
        /root/_hy2_url_ \
        ~/_hy2_url_

    if [[ -n "${SUDO_USER:-}" ]]; then
        local sudo_home
        sudo_home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
        if [[ -n "$sudo_home" ]]; then
            rm -f "${sudo_home}/_hy2_url_"
        fi
    fi

    if id -u hysteria >/dev/null 2>&1 && [[ "$(id -u hysteria)" -ne 0 ]]; then
        userdel -r hysteria 2>/dev/null || userdel hysteria 2>/dev/null || true
    fi
    if getent group hysteria >/dev/null 2>&1; then
        groupdel hysteria 2>/dev/null || true
    fi

    if command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload 2>/dev/null || true
        systemctl reset-failed 2>/dev/null || true
    fi
    sysctl --system >/dev/null 2>&1 || true

    echo
    echo -e "$green Hysteria 2 已彻底卸载清理完成 (现有 Xray 服务未受任何影响)! $none"
    echo "随时可重新运行一键部署命令:"
    echo -e "${cyan}bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/hy2.sh)${none}"
    echo
    exit 0
}

# 支持一键卸载: uninstall / remove / --uninstall / -u (可附加 -y 跳过确认)
case "${1:-}" in
    uninstall|remove|--uninstall|-u)
        uninstall_hy2 "${2:-}"
        ;;
esac

require_root

# 确保基础工具可用
if ! command -v curl >/dev/null 2>&1 || ! command -v openssl >/dev/null 2>&1 || ! command -v qrencode >/dev/null 2>&1; then
    apt-get update -qq
    apt-get install -y curl openssl qrencode ca-certificates -qq
fi

echo
echo -e "$yellow此脚本兼容 Debian 10+ / Ubuntu 20.04+ 系统, 可与 Xray REALITY (TCP 443) 零冲突共存.$none"
echo -e "仓库地址: ${cyan}https://github.com/lvtuwjl/xray-vless-reality${none}"
echo -e "默认监听 ${cyan}UDP 443${none}, 记得在云厂商安全组放行对应的 ${magenta}UDP 端口${none}!"
echo "----------------------------------------------------------------"

# 探测公网 IP
InFaces=($(ls /sys/class/net/ | grep -E '^(eth|ens|eno|esp|enp|enX|em|bond|venet|vif)'))
for i in "${InFaces[@]}"; do
    Public_IPv4=$(curl -4s --interface "$i" -m 2 https://www.cloudflare.com/cdn-cgi/trace | grep -oP "ip=\K.*$")
    Public_IPv6=$(curl -6s --interface "$i" -m 2 https://www.cloudflare.com/cdn-cgi/trace | grep -oP "ip=\K.*$")
    [[ -n "$Public_IPv4" ]] && IPv4="$Public_IPv4"
    [[ -n "$Public_IPv6" ]] && IPv6="$Public_IPv6"
done
[[ -z "$IPv4" ]] && IPv4=$(curl -4s -m 3 https://www.cloudflare.com/cdn-cgi/trace | grep -oP "ip=\K.*$")
[[ -z "$IPv6" ]] && IPv6=$(curl -6s -m 3 https://www.cloudflare.com/cdn-cgi/trace | grep -oP "ip=\K.*$")

default_sni=$(detect_default_sni)
default_password=$(generate_password)

# 参数模式: hy2.sh <4|6> [port_or_range] [sni_or_domain] [password] [acme_email] [acme_ca]
acme_ca="letsencrypt"
if [[ $# -ge 1 ]]; then
    case "${1}" in
        4)
            netstack=4
            ip="${IPv4}"
            ;;
        6)
            netstack=6
            ip="${IPv6}"
            ;;
        *)
            if [[ -n "$IPv4" ]]; then
                netstack=4
                ip="${IPv4}"
            elif [[ -n "$IPv6" ]]; then
                netstack=6
                ip="${IPv6}"
            else
                warn "没有获取到公共IP"
            fi
            ;;
    esac

    port_spec="${2:-443}"
    port_spec="${port_spec#:}"
    if ! validate_port_spec "$port_spec"; then
        warn "端口参数无效: ${port_spec} (支持单端口如 443, 范围如 30000-40000, 或组合如 443,30000-40000)"
        exit 1
    fi

    domain_or_sni="${3:-$default_sni}"
    domain_or_sni=$(normalize_domain "$domain_or_sni")
    password="${4:-$default_password}"
    acme_email="${5:-}"
    if [[ -n "$acme_email" ]]; then
        cert_mode="acme"
        if ! acme_ca=$(normalize_acme_ca "${6:-}"); then
            warn "ACME CA 参数无效: ${6} (仅支持 letsencrypt 或 zerossl)"
            exit 1
        fi
    else
        cert_mode="self"
    fi

    echo -e "$yellow netstack = ${cyan}${netstack}${none}"
    echo -e "$yellow 本机IP   = ${cyan}${ip}${none}"
    echo -e "$yellow UDP端口  = ${cyan}${port_spec}${none}"
    echo -e "$yellow 证书模式 = ${cyan}${cert_mode}${none}"
    [[ "$cert_mode" == "acme" ]] && echo -e "$yellow ACME CA  = ${cyan}${acme_ca}${none}"
    echo -e "$yellow SNI/域名 = ${cyan}${domain_or_sni}${none}"
    echo -e "$yellow 密码     = ${cyan}${password}${none}"
    echo "----------------------------------------------------------------"
else
    # ---- 交互模式 (一路回车即可懒人完成) ----
    if [[ -n "$IPv4" && -n "$IPv6" ]]; then
        echo -e "检测到双栈网络 (IPv4: ${cyan}${IPv4}${none}, IPv6: ${cyan}${IPv6}${none})"
        read -p "$(echo -e "选择入站协议 [${cyan}4${none}=IPv4 / ${cyan}6${none}=IPv6] (默认 4): ")" netstack
    fi
    if [[ "$netstack" == "6" ]]; then
        ip="${IPv6}"
    elif [[ -n "$IPv4" ]]; then
        netstack=4
        ip="${IPv4}"
    elif [[ -n "$IPv6" ]]; then
        netstack=6
        ip="${IPv6}"
    else
        warn "没有获取到公共IP"
    fi

    # UDP 端口 (支持单端口如 443, 端口范围如 30000-40000, 或组合如 443,30000-40000)
    while :; do
        echo -e "请输入监听的 ${yellow}UDP 端口${none} (支持 ${cyan}443${none}、${cyan}30000-40000${none} 或组合 ${cyan}443,30000-40000${none})"
        read -p "$(echo -e "(默认 Default ${cyan}443${none}, 与 Xray TCP 443 不冲突): ")" port_spec
        [[ -z "$port_spec" ]] && port_spec="443"
        port_spec="${port_spec#:}"
        if validate_port_spec "$port_spec"; then
            echo -e "$yellow UDP 端口 = ${cyan}${port_spec}${none}"
            echo "----------------------------------------------------------------"
            break
        else
            error
        fi
    done

    # 证书模式: 1=无域名自签(默认) / 2=自有域名 ACME 真证书
    echo -e "请选择 ${yellow}TLS 证书方式${none}:"
    echo -e "  ${cyan}1${none}. 无域名 — 本地生成自签证书 (默认, 零成本开箱即用)"
    echo -e "  ${cyan}2${none}. 有自有域名 — ACME 自动申请真证书 (默认 Let's Encrypt, 限频时自动切换 ZeroSSL; 需开放 TCP 80)"
    read -p "$(echo -e "请输入 1 或 2 (默认 ${cyan}1${none}): ")" cert_choice
    if [[ "$cert_choice" == "2" ]]; then
        cert_mode="acme"
        while :; do
            read -p "请输入已解析到本机 IP 的域名 (例如 hy2.example.com): " domain_or_sni
            domain_or_sni=$(normalize_domain "$domain_or_sni")
            if [[ -n "$domain_or_sni" && "$domain_or_sni" == *.* ]]; then
                break
            fi
            error
        done
        read -p "请输入用于 ACME 证书通知的邮箱 (例如 admin@${domain_or_sni}): " acme_email
        [[ -z "$acme_email" ]] && acme_email="admin@${domain_or_sni}"
    else
        cert_mode="self"
        read -p "$(echo -e "请输入自签证书伪装 SNI (默认 ${cyan}${default_sni}${none}): ")" domain_or_sni
        [[ -z "$domain_or_sni" ]] && domain_or_sni="$default_sni"
        domain_or_sni=$(normalize_domain "$domain_or_sni")
        acme_email=""
    fi
    echo -e "$yellow 证书模式 = ${cyan}${cert_mode}${none}, SNI/域名 = ${cyan}${domain_or_sni}${none}"
    echo "----------------------------------------------------------------"

    # 认证密码
    read -p "$(echo -e "请输入连接密码 (直接回车使用随机高强度密码 ${cyan}${default_password}${none}): ")" password
    [[ -z "$password" ]] && password="$default_password"
    echo -e "$yellow 密码 = ${cyan}${password}${none}"
    echo "----------------------------------------------------------------"
fi

pause

# 安装 Hysteria 2 官方二进制与 systemd 服务
echo
echo -e "$yellow正在通过官方脚本安装最新 Hysteria 2...$none"
echo "----------------------------------------------------------------"
bash <(curl -fsSL https://get.hy2.sh/)

# 确保端口跳跃/多端口模式下系统有 nftables 或 iptables
if [[ "$port_spec" == *-* || "$port_spec" == *,* ]]; then
    if ! command -v nft >/dev/null 2>&1 && ! command -v iptables >/dev/null 2>&1; then
        apt-get update -qq
        apt-get install -y nftables -qq
    fi
fi

# 优化 UDP 缓冲区 (Hysteria 2 / QUIC 官方推荐, 单独写 99-hy2-udp.conf 不影响 99-bbr.conf)
echo
echo -e "$yellow优化 Linux UDP 读写缓冲区 (QUIC 推荐配置)...$none"
echo "----------------------------------------------------------------"
cat > /etc/sysctl.d/99-hy2-udp.conf <<'EOF'
net.core.rmem_max=16777216
net.core.wmem_max=16777216
EOF
sysctl --system >/dev/null 2>&1 || true

# 若为自签模式, 生成自签证书
cert_sha256=""
if [[ "$cert_mode" == "self" ]]; then
    echo
    echo -e "$yellow生成本地自签 ECDSA TLS 证书 (SAN: ${domain_or_sni})...$none"
    echo "----------------------------------------------------------------"
    generate_self_signed_cert "/etc/hysteria" "$domain_or_sni"
    cert_sha256=$(get_cert_sha256 "/etc/hysteria/server.crt")
fi

# 确保 ACME 工作目录属主正确
if id hysteria >/dev/null 2>&1; then
    mkdir -p /var/lib/hysteria
    chown -R hysteria:hysteria /var/lib/hysteria
fi

# 写入配置文件
echo
echo -e "$yellow配置 /etc/hysteria/config.yaml$none"
echo "----------------------------------------------------------------"
write_hy2_config "/etc/hysteria/config.yaml" "$port_spec" "$cert_mode" "$domain_or_sni" "$acme_email" "$password" "/etc/hysteria" "$acme_ca"

# 启动并设置开机自启
echo
echo -e "$yellow启动并设置开机自启 hysteria-server.service$none"
echo "----------------------------------------------------------------"
systemctl daemon-reload
systemctl enable hysteria-server.service >/dev/null 2>&1 || true
systemctl stop hysteria-server.service 2>/dev/null || true
sleep 1

max_wait=10
if [[ "$cert_mode" == "acme" ]]; then
    max_wait=45
    echo -e "${cyan}正在通过 ${acme_ca} 申请 TLS 证书并启动服务 (最长等待 ${max_wait} 秒)...${none}"
fi
start_epoch=$(date +%s)
systemctl start hysteria-server.service

if ! wait_for_hy2_start "$start_epoch" "$max_wait"; then
    fail_logs=$(journalctl -u hysteria-server.service --since "@${start_epoch}" -n 40 --no-pager 2>/dev/null || true)
    if [[ "$cert_mode" == "acme" && "$acme_ca" == "letsencrypt" ]] && echo "$fail_logs" | grep -qiE "rateLimited|HTTP 429|too many certificates"; then
        warn "检测到 Let's Encrypt 签发配额超限 (常见于公共二级域名), 自动切换至 ZeroSSL 重新签发..."
        acme_ca="zerossl"
        write_hy2_config "/etc/hysteria/config.yaml" "$port_spec" "$cert_mode" "$domain_or_sni" "$acme_email" "$password" "/etc/hysteria" "$acme_ca"
        systemctl stop hysteria-server.service 2>/dev/null || true
        sleep 1
        echo -e "${cyan}正在通过 zerossl 申请 TLS 证书并启动服务 (最长等待 60 秒)...${none}"
        start_epoch=$(date +%s)
        systemctl start hysteria-server.service
        if ! wait_for_hy2_start "$start_epoch" 60; then
            warn "ZeroSSL 证书签发或服务启动失败! 最近日志如下:"
            journalctl -u hysteria-server.service --since "@${start_epoch}" -n 30 --no-pager || true
            exit 1
        fi
    else
        warn "Hysteria 2 启动失败! 最近日志如下:"
        journalctl -u hysteria-server.service --since "@${start_epoch}" -n 30 --no-pager || true
        exit 1
    fi
fi

# 生成分享链接与二维码
host_part="${ip}"
if [[ "$netstack" == "6" ]]; then
    host_part="[${ip}]"
fi
tag_label="${ip}"
[[ "$cert_mode" == "acme" ]] && tag_label="${domain_or_sni}"

hy2_url=$(build_hy2_url "$password" "$host_part" "$port_spec" "$cert_mode" "$domain_or_sni" "$tag_label")

echo
echo "---------- Hysteria 2 配置信息 ----------"
echo -e "$green ---提示: Hysteria 2 已启动 (与 Xray TCP 443 独立共存)--- $none"
if [[ "$cert_mode" == "acme" ]]; then
    echo -e "$yellow 地址 (Address) = ${cyan}${domain_or_sni}${none}"
else
    echo -e "$yellow 地址 (Address) = ${cyan}${ip}${none}"
fi
echo -e "$yellow UDP 端口 (Port) = ${cyan}${port_spec}${none}"
echo -e "$yellow 认证密码 (Auth) = ${cyan}${password}${none}"
echo -e "$yellow SNI             = ${cyan}${domain_or_sni}${none}"
if [[ "$cert_mode" == "self" ]]; then
    echo -e "$yellow 跳过证书验证    = ${cyan}true (insecure=1)${none}"
    echo -e "$yellow 证书 SHA256     = ${cyan}${cert_sha256}${none}"
    echo -e "$yellow 伪装站点        = ${cyan}https://${domain_or_sni}/${none}"
else
    ca_label="Let's Encrypt"
    [[ "$acme_ca" == "zerossl" ]] && ca_label="ZeroSSL"
    echo -e "$yellow TLS 证书        = ${cyan}ACME 自动签发 (${ca_label})${none}"
    echo -e "$yellow 伪装站点        = ${cyan}https://rust-lang.org/${none}"
fi
echo -e "$yellow 重要提醒        = ${magenta}请确保云安全组已放行 UDP ${port_spec} 端口!${none}"
echo
echo "---------- Hysteria 2 URL ----------"
echo -e "${cyan}${hy2_url}${none}"
echo
sleep 2
echo "以下两个二维码完全一样的内容"
qrencode -t UTF8 "$hy2_url"
qrencode -t ANSI "$hy2_url"
echo
echo "---------- END -------------"
echo "以上节点信息已保存到 ~/_hy2_url_ (仅当前用户可读)"

(
    umask 077
    echo "$hy2_url" > ~/_hy2_url_
    chmod 600 ~/_hy2_url_
    echo "以下两个二维码完全一样的内容" >> ~/_hy2_url_
    qrencode -t UTF8 "$hy2_url" >> ~/_hy2_url_
    qrencode -t ANSI "$hy2_url" >> ~/_hy2_url_
)
