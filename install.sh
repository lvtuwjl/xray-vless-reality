#!/usr/bin/env bash
# 等待1秒, 避免curl下载脚本的打印与脚本本身的显示冲突, 吃掉了提示用户按回车继续的信息
sleep 1

echo -e "                     _ ___                   \n ___ ___ __ __ ___ _| |  _|___ __ __   _ ___ \n|-_ |_  |  |  |-_ | _ |   |- _|  |  |_| |_  |\n|___|___|  _  |___|___|_|_|___|  _  |___|___|\n        |_____|               |_____|        "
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

find_xray_bin() {
    if command -v xray >/dev/null 2>&1; then
        XRAY_BIN="$(command -v xray)"
    elif [[ -x /usr/local/bin/xray ]]; then
        XRAY_BIN="/usr/local/bin/xray"
    else
        XRAY_BIN="xray"
    fi
}

# 生成并解析 x25519 公私钥, 兼容新旧版本 Xray 输出格式:
# 旧版: Private key: xxx / Public key: xxx
# 新版: PrivateKey: xxx / Password (PublicKey): xxx / Hash32: xxx
generate_x25519_keys() {
    local input_key="$1"
    local output priv pub
    find_xray_bin
    if [[ -n "$input_key" ]]; then
        output=$("$XRAY_BIN" x25519 -i="$input_key" 2>&1)
    else
        output=$("$XRAY_BIN" x25519 2>&1)
    fi
    priv=$(printf '%s\n' "$output" | awk '/^[[:space:]]*Private[[:space:]]*[Kk]ey:/ {print $NF; exit}')
    pub=$(printf '%s\n' "$output" | awk '/^[[:space:]]*(Public[[:space:]]*[Kk]ey|Password[[:space:]]*\(PublicKey\)|Password):/ {print $NF; exit}')
    if [[ -z "$priv" || -z "$pub" ]]; then
        return 1
    fi
    X25519_PRIV="$priv"
    X25519_PUB="$pub"
    return 0
}

restart_xray() {
    if command -v systemctl >/dev/null 2>&1; then
        systemctl restart xray
    else
        service xray restart
    fi
}

require_root() {
    if [[ $EUID -ne 0 ]]; then
        warn "请使用 root 用户或 sudo 运行此脚本! 例如先执行 sudo -i 后再运行."
        exit 1
    fi
}

uninstall_xray() {
    require_root
    echo
    echo -e "$yellow即将彻底卸载 Xray 及本脚本生成的全部配置:$none"
    echo "  - 停止并移除 xray 服务、二进制程序与 geodata"
    echo "  - 删除 /usr/local/etc/xray、/var/log/xray、/usr/local/share/xray"
    echo "  - 删除节点信息文件 (~/_vless_reality_url_)"
    echo "  - 删除本脚本写入的 BBR 配置 (/etc/sysctl.d/99-bbr.conf、/etc/modules-load.d/bbr.conf)"
    echo "  - 移除专用系统用户/组 xray (保留 curl/wget/sudo/jq 等基础系统工具)"
    echo "----------------------------------------------------------------"
    if [[ "$1" != "-y" && "$1" != "--yes" ]]; then
        pause
    fi

    echo
    echo -e "$yellow正在停止 Xray 服务与进程...$none"
    if command -v systemctl >/dev/null 2>&1; then
        systemctl stop xray 2>/dev/null || true
        systemctl disable xray 2>/dev/null || true
        systemctl stop logrotate@xray.timer 2>/dev/null || true
        systemctl disable logrotate@xray.timer 2>/dev/null || true
    elif command -v service >/dev/null 2>&1; then
        service xray stop 2>/dev/null || true
    fi
    pkill -x xray 2>/dev/null || true

    echo -e "$yellow正在调用 Xray 官方卸载脚本 (--purge)...$none"
    if command -v curl >/dev/null 2>&1; then
        bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ remove --purge 2>/dev/null || true
    fi

    echo -e "$yellow正在清理残留文件、日志、节点信息与 BBR 配置...$none"
    rm -rf \
        /usr/local/bin/xray \
        /usr/local/etc/xray \
        /usr/local/share/xray \
        /var/log/xray \
        /run/xray \
        /etc/systemd/system/xray.service \
        /etc/systemd/system/xray@.service \
        /etc/systemd/system/xray.service.d \
        /etc/systemd/system/xray@.service.d \
        /etc/logrotate.d/xray \
        /etc/systemd/system/logrotate@.service \
        /etc/systemd/system/logrotate@.timer \
        /etc/sysctl.d/99-bbr.conf \
        /etc/modules-load.d/bbr.conf \
        /root/_vless_reality_url_ \
        ~/_vless_reality_url_ \
        /root/_ss_url_ \
        ~/_ss_url_

    if [[ -n "${SUDO_USER:-}" ]]; then
        local sudo_home
        sudo_home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
        if [[ -n "$sudo_home" ]]; then
            rm -f "${sudo_home}/_vless_reality_url_" "${sudo_home}/_ss_url_"
        fi
    fi

    # 清理 Xray 专用系统用户与用户组, 避免重装时残留旧用户触发告警
    if id -u xray >/dev/null 2>&1 && [[ "$(id -u xray)" -ne 0 ]]; then
        userdel xray 2>/dev/null || true
    fi
    if getent group xray >/dev/null 2>&1; then
        groupdel xray 2>/dev/null || true
    fi

    if command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload 2>/dev/null || true
        systemctl reset-failed 2>/dev/null || true
    fi
    sysctl --system >/dev/null 2>&1 || true

    echo
    echo -e "$green Xray 已彻底卸载清理完成! $none"
    echo "随时可重新运行一键部署命令进行全新安装 (所有 UUID/密钥/配置都会重新生成):"
    echo -e "${cyan}bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh)${none}"
    echo
    exit 0
}

# 干净且国内可直连的默认 SNI 候选池 (46 个, 覆盖开源/开发/硬件/亚太/欧洲企业官网, 避开墙外站点及 microsoft/apple/icloud/.cn/.ru/.ir)
SNI_CANDIDATES=(
    # 科技 / 硬件 / 芯片
    "www.amazon.com"
    "aws.amazon.com"
    "www.oracle.com"
    "www.cisco.com"
    "www.nvidia.com"
    "www.intel.com"
    "www.amd.com"
    "www.dell.com"
    "www.hp.com"
    "www.ibm.com"
    "www.qualcomm.com"
    "www.broadcom.com"
    "www.arm.com"
    "www.logitech.com"
    "www.asus.com"
    "www.acer.com"
    "www.lenovo.com"
    # 日韩 / 亚太常见企业站 (亚太/新加坡/日本/香港 VPS 通常延迟很低)
    "www.sony.com"
    "www.sony.jp"
    "www.samsung.com"
    "www.nintendo.com"
    "www.canon.com"
    "www.nikon.com"
    "www.panasonic.com"
    "www.toyota.com"
    "www.honda.com"
    "www.rakuten.co.jp"
    "www.ntt.com"
    "www.fujitsu.com"
    # 欧洲 / 工业 / 消费品牌 (相对冷门、不易撞车)
    "www.siemens.com"
    "www.bosch.com"
    "www.philips.com"
    "www.bmw.com"
    "www.volkswagen.com"
    "www.ikea.com"
    "www.adidas.com"
    "www.nike.com"
    # 开源 / 开发 / 国际服务 (国内可直连)
    "rust-lang.org"
    "www.python.org"
    "www.mozilla.org"
    "www.debian.org"
    "www.ubuntu.com"
    "www.adobe.com"
    "www.salesforce.com"
    "www.sap.com"
    "www.ebay.com"
)

normalize_sni_domain() {
    local d="$1"
    d="${d#https://}"
    d="${d#http://}"
    d="${d%%/*}"
    d="${d%%:*}"
    printf '%s' "${d,,}"
}

is_risky_sni() {
    local d="${1,,}"
    [[ "$d" == *.ru || "$d" == *.ir || "$d" == *.cn || "$d" == *apple* || "$d" == *icloud* || "$d" == *microsoft* ]]
}

# 探测单个域名是否适合作为 REALITY SNI (必须支持 TLS 1.3 + HTTP/2 且无跨域名跳转)
# 成功时 stdout 输出 TLS 握手耗时(毫秒) 并返回 0
probe_sni_domain() {
    local target="$1"
    local result http_ver app_time redir_url http_code redir_host ms
    result=$(LC_ALL=C curl -sS -o /dev/null --head --tlsv1.3 --http2 \
        --connect-timeout 2 --max-time 3 \
        -A "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36" \
        -w '%{http_version}|%{time_appconnect}|%{redirect_url}|%{http_code}' \
        "https://${target}" 2>/dev/null) || return 1

    IFS='|' read -r http_ver app_time redir_url http_code <<< "$result"
    [[ "$http_ver" == "2" ]] || return 1
    [[ "$http_code" =~ ^[1-5][0-9]{2}$ ]] || return 1

    if [[ -n "$redir_url" && "$redir_url" == http*://* ]]; then
        redir_host=$(normalize_sni_domain "$redir_url")
        if [[ -n "$redir_host" && "$redir_host" != "${target,,}" ]]; then
            return 1
        fi
    fi

    ms=$(LC_ALL=C awk -v t="$app_time" 'BEGIN { printf "%d", t * 1000 }')
    [[ "$ms" -gt 0 ]] || ms=1
    printf '%s' "$ms"
    return 0
}

# 限并发探测候选池, 按 TLS 1.3 + H2 握手延迟排序并严格优选延迟最低的第 1 名
# 结果保存在全局变量 SELECTED_SNI 和 SELECTED_SNI_MS 中
select_best_sni() {
    local exclude_domain="${1,,}"
    local tmpdir idx d ms line max_jobs=15
    local -a sorted_lines=()

    SELECTED_SNI=""
    SELECTED_SNI_MS=""

    echo -e "$yellow正在从 ${#SNI_CANDIDATES[@]} 个候选域名中并发测速优选最佳 SNI (TLS 1.3 + HTTP/2)...$none"
    tmpdir=$(mktemp -d)
    idx=0
    for d in "${SNI_CANDIDATES[@]}"; do
        while [[ $(jobs -rp | wc -l) -ge $max_jobs ]]; do
            sleep 0.1
        done
        (
            if ms=$(probe_sni_domain "$d"); then
                printf '%06d %s\n' "$ms" "$d" > "${tmpdir}/${idx}"
            fi
        ) &
        idx=$((idx + 1))
    done
    wait

    while IFS= read -r line; do
        [[ -n "$line" ]] && sorted_lines+=("$line")
    done < <(cat "${tmpdir}"/* 2>/dev/null | sort -n)
    rm -rf "$tmpdir"

    if [[ ${#sorted_lines[@]} -eq 0 ]]; then
        SELECTED_SNI="www.amazon.com"
        SELECTED_SNI_MS=""
        warn "自动探测候选域名未全部连通, 回退使用默认干净域名: ${SELECTED_SNI}"
        return 0
    fi

    echo -e "${green}自动探测完成 (${#sorted_lines[@]}/${#SNI_CANDIDATES[@]} 个通过 TLS 1.3 + H2 校验), 延迟最低的前 5 个可用 SNI:${none}"
    local rank=1
    for line in "${sorted_lines[@]}"; do
        ms=$((10#${line%% *}))
        d="${line#* }"
        if [[ $rank -le 5 ]]; then
            echo -e "  ${rank}. ${cyan}${d}${none} (${ms}ms)"
        fi
        if [[ -z "$SELECTED_SNI" ]]; then
            if [[ -z "$exclude_domain" || "${d,,}" != "$exclude_domain" ]]; then
                SELECTED_SNI="$d"
                SELECTED_SNI_MS="$ms"
            fi
        fi
        rank=$((rank + 1))
    done

    if [[ -z "$SELECTED_SNI" ]]; then
        line="${sorted_lines[0]}"
        SELECTED_SNI_MS=$((10#${line%% *}))
        SELECTED_SNI="${line#* }"
    fi

    echo -e "${yellow}已自动优选延迟最低 SNI: ${cyan}${SELECTED_SNI}${none} (${SELECTED_SNI_MS}ms)"
    return 0
}

# 清理旧版 config.json 中的 JSONC 注释 (// 和 /* */), 保留字符串字面量内容不变
strip_jsonc_comments() {
    local src="$1"
    if command -v perl >/dev/null 2>&1; then
        perl -0777 -pe 's{("(?:\\.|[^"\\])*")|//[^\n]*|/\*.*?\*/}{$1 // ""}gse' "$src"
    elif command -v python3 >/dev/null 2>&1; then
        python3 - "$src" <<'PY'
import re, sys
s = open(sys.argv[1], encoding="utf-8").read()
pattern = re.compile(r'("(?:\\.|[^"\\])*")|//[^\n]*|/\*.*?\*/', re.S)
sys.stdout.write(pattern.sub(lambda m: m.group(1) or "", s))
PY
    else
        cat "$src"
    fi
}

change_sni() {
    require_root
    local target_domain="$1"
    local config_file="/usr/local/etc/xray/config.json"
    local backup_file="/usr/local/etc/xray/config.json.bak"

    if [[ ! -f "$config_file" ]]; then
        warn "未找到 ${config_file}, 请先部署 Xray 再更换 SNI."
        exit 1
    fi
    if ! command -v jq >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
        apt-get update -qq
        apt-get -y install curl jq -qq
    fi

    # 兼容旧版带 // 注释的 config.json (自动清理注释为标准 JSON 后交给 jq 处理)
    local clean_src
    clean_src=$(mktemp)
    if jq empty "$config_file" >/dev/null 2>&1; then
        cp "$config_file" "$clean_src"
    else
        echo -e "$yellow检测到 ${config_file} 包含 JSONC 注释, 正在自动兼容解析并转为标准 JSON...$none"
        strip_jsonc_comments "$config_file" > "$clean_src"
        if ! jq empty "$clean_src" >/dev/null 2>&1; then
            rm -f "$clean_src"
            warn "无法解析 ${config_file}, 请检查 JSON 格式是否损坏."
            exit 1
        fi
    fi

    local current_sni
    current_sni=$(jq -r '[.inbounds[] | select(.streamSettings.security == "reality")][0].streamSettings.realitySettings.serverNames[0] // empty' "$clean_src" 2>/dev/null || true)
    echo
    echo -e "$yellow当前 SNI = ${cyan}${current_sni:-未知}${none}"
    echo "----------------------------------------------------------------"

    if [[ -n "$target_domain" ]]; then
        target_domain=$(normalize_sni_domain "$target_domain")
        if [[ -z "$target_domain" ]]; then
            rm -f "$clean_src"
            error
            exit 1
        fi
        if is_risky_sni "$target_domain"; then
            warn "警告: ${target_domain} 命中 Xray 提示的高风险域名名单 (microsoft/apple/icloud/.cn/.ru/.ir), 建议换用其他域名."
        fi
        local ms
        if ms=$(probe_sni_domain "$target_domain"); then
            echo -e "${green}域名体检通过: ${cyan}${target_domain}${none} (支持 TLS 1.3 + HTTP/2, 握手 ${ms}ms)"
        else
            warn "注意: ${target_domain} 未通过 TLS 1.3 + HTTP/2 无跳转检测, 可能不适合作为 REALITY SNI. 如仍要强制使用请按回车, 否则 Ctrl+C 取消."
            pause
        fi
    else
        select_best_sni "$current_sni"
        target_domain="$SELECTED_SNI"
    fi

    cp -a "$config_file" "$backup_file"
    local tmp_cfg
    tmp_cfg=$(mktemp)
    if ! jq --arg d "$target_domain" \
        '(.inbounds[] | select(.streamSettings.security == "reality") | .streamSettings.realitySettings) |= (.dest = ($d + ":443") | .serverNames = [$d])' \
        "$clean_src" > "$tmp_cfg"; then
        rm -f "$tmp_cfg" "$clean_src"
        warn "更新 ${config_file} 失败, 未做修改."
        exit 1
    fi
    rm -f "$clean_src"
    mv "$tmp_cfg" "$config_file"

    if id xray >/dev/null 2>&1; then
        chown 0:xray "$config_file"
        chmod 640 "$config_file"
        mkdir -p /var/log/xray
        chown -R xray:xray /var/log/xray
    fi

    find_xray_bin
    local test_ok=0
    if id xray >/dev/null 2>&1 && command -v sudo >/dev/null 2>&1; then
        sudo -u xray "$XRAY_BIN" run -test -c "$config_file" && test_ok=1
    else
        "$XRAY_BIN" run -test -c "$config_file" && test_ok=1
    fi
    if id xray >/dev/null 2>&1; then
        chown -R xray:xray /var/log/xray
    fi

    if [[ $test_ok -ne 1 ]]; then
        warn "新配置校验失败, 正在自动回滚旧配置..."
        mv "$backup_file" "$config_file"
        exit 1
    fi

    restart_xray
    sleep 1
    if command -v systemctl >/dev/null 2>&1 && ! systemctl is-active --quiet xray; then
        warn "重启 Xray 失败, 正在自动回滚旧配置..."
        mv "$backup_file" "$config_file"
        restart_xray
        exit 1
    fi
    rm -f "$backup_file"

    # 重新生成节点链接与二维码
    local port uuid private_key public_key shortid fingerprint spiderx ip host_part vless_reality_url
    port=$(jq -r '[.inbounds[] | select(.streamSettings.security == "reality")][0].port' "$config_file")
    uuid=$(jq -r '[.inbounds[] | select(.streamSettings.security == "reality")][0].settings.clients[0].id' "$config_file")
    private_key=$(jq -r '[.inbounds[] | select(.streamSettings.security == "reality")][0].streamSettings.realitySettings.privateKey' "$config_file")
    shortid=$(jq -r '[.inbounds[] | select(.streamSettings.security == "reality")][0].streamSettings.realitySettings.shortIds[0] // ""' "$config_file")
    fingerprint="chrome"
    spiderx=""

    if generate_x25519_keys "$private_key"; then
        public_key="$X25519_PUB"
    else
        warn "从现有私钥推导公钥失败, 请手动核对客户端公钥."
        public_key=""
    fi

    # 尽量保留原 ~/_vless_reality_url_ 中的服务器地址 (含 IPv6 方括号)
    if [[ -f ~/_vless_reality_url_ ]]; then
        local old_url
        old_url=$(head -n 1 ~/_vless_reality_url_)
        host_part=$(printf '%s' "$old_url" | sed -nE 's#^vless://[^@]+@(\[[^]]+\]|[^:/?]+):[0-9]+.*#\1#p')
    fi
    if [[ -z "$host_part" ]]; then
        ip=$(curl -4s -m 3 https://www.cloudflare.com/cdn-cgi/trace | grep -oP "ip=\K.*$")
        if [[ -z "$ip" ]]; then
            ip=$(curl -6s -m 3 https://www.cloudflare.com/cdn-cgi/trace | grep -oP "ip=\K.*$")
            [[ -n "$ip" ]] && host_part="[${ip}]"
        else
            host_part="$ip"
        fi
    fi

    vless_reality_url="vless://${uuid}@${host_part}:${port}?flow=xtls-rprx-vision&encryption=none&type=tcp&security=reality&sni=${target_domain}&fp=${fingerprint}&pbk=${public_key}&sid=${shortid}&spx=${spiderx}#VLESS_R_${host_part}"

    echo
    echo -e "$green SNI 已成功更换为: ${cyan}${target_domain}${none}"
    echo -e "$yellow提示: 已有客户端只需把原节点的 SNI 字段改成 ${cyan}${target_domain}${yellow} 即可生效, 无需重新导入!$none"
    echo
    echo "---------- 新 VLESS Reality URL ----------"
    echo -e "${cyan}${vless_reality_url}${none}"
    echo
    if command -v qrencode >/dev/null 2>&1; then
        qrencode -t UTF8 "$vless_reality_url"
        (
            umask 077
            echo "$vless_reality_url" > ~/_vless_reality_url_
            chmod 600 ~/_vless_reality_url_
            echo "以下两个二维码完全一样的内容" >> ~/_vless_reality_url_
            qrencode -t UTF8 "$vless_reality_url" >> ~/_vless_reality_url_
            qrencode -t ANSI "$vless_reality_url" >> ~/_vless_reality_url_
        )
    else
        (
            umask 077
            echo "$vless_reality_url" > ~/_vless_reality_url_
            chmod 600 ~/_vless_reality_url_
        )
    fi
    echo "新节点信息已更新到 ~/_vless_reality_url_"
    exit 0
}

generate_ss_password() {
    local method="$1"
    case "$method" in
        2022-blake3-aes-128-gcm)
            openssl rand -base64 16 | tr -d '\n'
            ;;
        2022-blake3-aes-256-gcm|2022-blake3-chacha20-poly1305)
            openssl rand -base64 32 | tr -d '\n'
            ;;
        *)
            if command -v openssl >/dev/null 2>&1; then
                openssl rand -base64 18 | tr '+/=' 'AbC' | tr -d '\n'
            else
                od -An -tx1 -N12 /dev/urandom | tr -d ' \n'
            fi
            ;;
    esac
}

build_ss_url() {
    local method="$1"
    local password="$2"
    local host_part="$3"
    local port="$4"
    local userinfo
    userinfo=$(printf '%s:%s' "$method" "$password" | base64 -w 0 | tr '+/' '-_' | tr -d '=')
    printf 'ss://%s@%s:%s#SS_%s' "$userinfo" "$host_part" "$port" "$host_part"
}

# 一键向现有 Xray 配置添加或更新 Shadowsocks 入站 (适合作为链式代理落地节点)
# 用法: install.sh ss [port=28443] [method=aes-256-gcm] [password=自动随机]
add_ss_inbound() {
    require_root
    local ss_port="${1:-28443}"
    local ss_method="${2:-aes-256-gcm}"
    local ss_password="${3:-}"
    local config_file="/usr/local/etc/xray/config.json"
    local backup_file="/usr/local/etc/xray/config.json.bak"

    if [[ ! -f "$config_file" ]]; then
        warn "未找到 ${config_file}, 请先部署 Xray 再添加 Shadowsocks 入站."
        exit 1
    fi

    if ! [[ "$ss_port" =~ ^[0-9]+$ ]] || (( ss_port < 1 || ss_port > 65535 )); then
        warn "端口无效: ${ss_port} (有效范围 1-65535)"
        exit 1
    fi

    case "$ss_method" in
        aes-256-gcm|aes-128-gcm|chacha20-ietf-poly1305|2022-blake3-aes-128-gcm|2022-blake3-aes-256-gcm|2022-blake3-chacha20-poly1305)
            ;;
        *)
            warn "不支持的加密方式: ${ss_method} (支持: aes-256-gcm / aes-128-gcm / chacha20-ietf-poly1305 / 2022-blake3-aes-128-gcm / 2022-blake3-aes-256-gcm)"
            exit 1
            ;;
    esac

    if ! command -v jq >/dev/null 2>&1 || ! command -v openssl >/dev/null 2>&1 || ! command -v qrencode >/dev/null 2>&1; then
        apt-get update -qq
        apt-get install -y curl jq openssl qrencode -qq
    fi

    local clean_src
    clean_src=$(mktemp)
    if jq empty "$config_file" >/dev/null 2>&1; then
        cp "$config_file" "$clean_src"
    else
        echo -e "$yellow检测到 ${config_file} 包含 JSONC 注释, 正在自动兼容解析并转为标准 JSON...$none"
        strip_jsonc_comments "$config_file" > "$clean_src"
        if ! jq empty "$clean_src" >/dev/null 2>&1; then
            rm -f "$clean_src"
            warn "无法解析 ${config_file}, 请检查 JSON 格式是否损坏."
            exit 1
        fi
    fi

    # 检查端口是否与现有的非 Shadowsocks 入站冲突 (例如 VLESS REALITY 443)
    local conflict_proto
    conflict_proto=$(jq -r --argjson p "$ss_port" \
        '[.inbounds[] | select(.protocol != "shadowsocks" and .tag != "ss-in" and .port == $p)][0].protocol // empty' \
        "$clean_src" 2>/dev/null || true)
    if [[ -n "$conflict_proto" ]]; then
        rm -f "$clean_src"
        warn "端口 ${ss_port} 已被现有 ${conflict_proto} 入站占用, 请换一个端口!"
        exit 1
    fi

    if [[ -z "$ss_password" ]]; then
        ss_password=$(generate_ss_password "$ss_method")
    fi

    cp -a "$config_file" "$backup_file"
    local tmp_cfg
    tmp_cfg=$(mktemp)
    if ! jq --argjson port "$ss_port" --arg method "$ss_method" --arg password "$ss_password" '
        .inbounds = (
            [(.inbounds // [])[] | select(.protocol != "shadowsocks" and .tag != "ss-in")]
            + [{
                "tag": "ss-in",
                "listen": "0.0.0.0",
                "port": $port,
                "protocol": "shadowsocks",
                "settings": {
                    "method": $method,
                    "password": $password,
                    "network": "tcp,udp"
                },
                "sniffing": {
                    "enabled": true,
                    "destOverride": ["http", "tls", "quic"],
                    "routeOnly": true
                }
            }]
        )
    ' "$clean_src" > "$tmp_cfg"; then
        rm -f "$tmp_cfg" "$clean_src"
        warn "更新 ${config_file} 失败, 未做修改."
        exit 1
    fi
    rm -f "$clean_src"
    mv "$tmp_cfg" "$config_file"

    if id xray >/dev/null 2>&1; then
        chown 0:xray "$config_file"
        chmod 640 "$config_file"
        mkdir -p /var/log/xray
        chown -R xray:xray /var/log/xray
    fi

    find_xray_bin
    local test_ok=0
    if id xray >/dev/null 2>&1 && command -v sudo >/dev/null 2>&1; then
        sudo -u xray "$XRAY_BIN" run -test -c "$config_file" && test_ok=1
    else
        "$XRAY_BIN" run -test -c "$config_file" && test_ok=1
    fi
    if id xray >/dev/null 2>&1; then
        chown -R xray:xray /var/log/xray
    fi

    if [[ $test_ok -ne 1 ]]; then
        warn "新配置校验失败, 正在自动回滚旧配置..."
        mv "$backup_file" "$config_file"
        exit 1
    fi

    restart_xray
    sleep 1
    if command -v systemctl >/dev/null 2>&1 && ! systemctl is-active --quiet xray; then
        warn "重启 Xray 失败, 正在自动回滚旧配置..."
        mv "$backup_file" "$config_file"
        restart_xray
        exit 1
    fi
    rm -f "$backup_file"

    # 获取公网 IP (优先沿用 ~/_vless_reality_url_ 中的主机地址)
    local ip host_part ss_url
    if [[ -f ~/_vless_reality_url_ ]]; then
        local old_url
        old_url=$(head -n 1 ~/_vless_reality_url_)
        host_part=$(printf '%s' "$old_url" | sed -nE 's#^vless://[^@]+@(\[[^]]+\]|[^:/?]+):[0-9]+.*#\1#p')
    fi
    if [[ -z "$host_part" ]]; then
        ip=$(curl -4s -m 3 https://www.cloudflare.com/cdn-cgi/trace | grep -oP "ip=\K.*$")
        if [[ -z "$ip" ]]; then
            ip=$(curl -6s -m 3 https://www.cloudflare.com/cdn-cgi/trace | grep -oP "ip=\K.*$")
            [[ -n "$ip" ]] && host_part="[${ip}]"
        else
            host_part="$ip"
        fi
    fi

    ss_url=$(build_ss_url "$ss_method" "$ss_password" "$host_part" "$ss_port")

    echo
    echo "---------- Shadowsocks (SS) 落地配置信息 ----------"
    echo -e "$green ---提示: SS 入站已添加并生效 (现有 VLESS REALITY 未受影响)--- $none"
    echo -e "$yellow 地址 (Address)  = ${cyan}${host_part}${none}"
    echo -e "$yellow 端口 (Port)     = ${cyan}${ss_port}${none} (TCP + UDP)"
    echo -e "$yellow 加密 (Method)   = ${cyan}${ss_method}${none}"
    echo -e "$yellow 密码 (Password) = ${cyan}${ss_password}${none}"
    echo -e "$yellow 防火墙提醒      = ${magenta}请在云安全组放行 TCP+UDP ${ss_port} (做链式落地时, 源 IP 仅放行中转机IP/32 更安全!)${none}"
    echo
    echo "---------- Shadowsocks URL ----------"
    echo -e "${cyan}${ss_url}${none}"
    echo
    sleep 1
    echo "以下两个二维码完全一样的内容"
    qrencode -t UTF8 "$ss_url"
    qrencode -t ANSI "$ss_url"
    echo
    echo "---------- END -------------"
    echo "以上 SS 节点信息已保存到 ~/_ss_url_ (仅当前用户可读)"

    (
        umask 077
        echo "$ss_url" > ~/_ss_url_
        chmod 600 ~/_ss_url_
        echo "以下两个二维码完全一样的内容" >> ~/_ss_url_
        qrencode -t UTF8 "$ss_url" >> ~/_ss_url_
        qrencode -t ANSI "$ss_url" >> ~/_ss_url_
    )
    exit 0
}

# 一键单独移除 Shadowsocks 入站 (保留现有 VLESS REALITY)
remove_ss_inbound() {
    require_root
    local config_file="/usr/local/etc/xray/config.json"
    local backup_file="/usr/local/etc/xray/config.json.bak"

    if [[ ! -f "$config_file" ]]; then
        warn "未找到 ${config_file}."
        exit 1
    fi
    if ! command -v jq >/dev/null 2>&1; then
        apt-get update -qq
        apt-get install -y jq -qq
    fi

    local clean_src
    clean_src=$(mktemp)
    if jq empty "$config_file" >/dev/null 2>&1; then
        cp "$config_file" "$clean_src"
    else
        strip_jsonc_comments "$config_file" > "$clean_src"
        if ! jq empty "$clean_src" >/dev/null 2>&1; then
            rm -f "$clean_src"
            warn "无法解析 ${config_file}, 请检查 JSON 格式."
            exit 1
        fi
    fi

    cp -a "$config_file" "$backup_file"
    local tmp_cfg
    tmp_cfg=$(mktemp)
    if ! jq '.inbounds = [(.inbounds // [])[] | select(.protocol != "shadowsocks" and .tag != "ss-in")]' \
        "$clean_src" > "$tmp_cfg"; then
        rm -f "$tmp_cfg" "$clean_src"
        warn "更新 ${config_file} 失败."
        exit 1
    fi
    rm -f "$clean_src"
    mv "$tmp_cfg" "$config_file"

    if id xray >/dev/null 2>&1; then
        chown 0:xray "$config_file"
        chmod 640 "$config_file"
        mkdir -p /var/log/xray
        chown -R xray:xray /var/log/xray
    fi

    find_xray_bin
    local test_ok=0
    if id xray >/dev/null 2>&1 && command -v sudo >/dev/null 2>&1; then
        sudo -u xray "$XRAY_BIN" run -test -c "$config_file" && test_ok=1
    else
        "$XRAY_BIN" run -test -c "$config_file" && test_ok=1
    fi
    if id xray >/dev/null 2>&1; then
        chown -R xray:xray /var/log/xray
    fi

    if [[ $test_ok -ne 1 ]]; then
        warn "配置校验失败, 正在自动回滚..."
        mv "$backup_file" "$config_file"
        exit 1
    fi

    restart_xray
    rm -f "$backup_file" /root/_ss_url_ ~/_ss_url_
    if [[ -n "${SUDO_USER:-}" ]]; then
        local sudo_home
        sudo_home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
        [[ -n "$sudo_home" ]] && rm -f "${sudo_home}/_ss_url_"
    fi

    echo
    echo -e "$green Shadowsocks (SS) 入站已移除, 现有 VLESS REALITY 服务正常运行! $none"
    exit 0
}

# 支持子命令: 一键卸载 (uninstall) / 一键更换 SNI (sni) / 添加或移除 SS 入站 (ss / ss-remove)
case "${1:-}" in
    uninstall|remove|--uninstall|-u)
        uninstall_xray "${2:-}"
        ;;
    sni|--sni)
        change_sni "${2:-}"
        ;;
    ss|--ss)
        add_ss_inbound "${2:-}" "${3:-}" "${4:-}"
        ;;
    ss-remove|--ss-remove|remove-ss)
        remove_ss_inbound
        ;;
esac

require_root

# 确保有 curl 和 wget
if ! command -v curl >/dev/null 2>&1 || ! command -v wget >/dev/null 2>&1; then
    apt-get update -qq
    apt-get -y install curl wget -qq
fi

# 说明
echo
echo -e "$yellow此脚本仅兼容于Debian 10+系统. 如果你的系统不符合,请Ctrl+C退出脚本$none"
echo -e "可以去 ${cyan}https://github.com/lvtuwjl/xray-vless-reality${none} 查看脚本整体思路和关键命令, 以便针对你自己的系统做出调整."
echo -e "上游原仓库: ${cyan}https://github.com/crazypeace/xray-vless-reality${none}"
echo -e "本脚本支持带参数执行, 省略交互过程, 详见GitHub."
echo "----------------------------------------------------------------"

# 本机 IP
InFaces=($(ls /sys/class/net/ | grep -E '^(eth|ens|eno|esp|enp|enX|em|bond|venet|vif)'))

for i in "${InFaces[@]}"; do  # 从网口循环获取IP
    # 增加超时时间, 以免在某些网络环境下请求IPv6等待太久
    Public_IPv4=$(curl -4s --interface "$i" -m 2 https://www.cloudflare.com/cdn-cgi/trace | grep -oP "ip=\K.*$")
    Public_IPv6=$(curl -6s --interface "$i" -m 2 https://www.cloudflare.com/cdn-cgi/trace | grep -oP "ip=\K.*$")

    if [[ -n "$Public_IPv4" ]]; then  # 检查是否获取到IP地址
        IPv4="$Public_IPv4"
    fi
    if [[ -n "$Public_IPv6" ]]; then  # 检查是否获取到IP地址
        IPv6="$Public_IPv6"
    fi
done

# 若按网卡遍历未获取到公网IP, 回退到默认路由探测
if [[ -z "$IPv4" ]]; then
    IPv4=$(curl -4s -m 3 https://www.cloudflare.com/cdn-cgi/trace | grep -oP "ip=\K.*$")
fi
if [[ -z "$IPv6" ]]; then
    IPv6=$(curl -6s -m 3 https://www.cloudflare.com/cdn-cgi/trace | grep -oP "ip=\K.*$")
fi

# 使用本地内核密码学真随机生成 UUID (不向第三方服务发送本机信息)
default_uuid=$(cat /proc/sys/kernel/random/uuid 2>/dev/null || true)

# ----------------------------------------------------------------
# 检测是否定义了任意一个环境变量
# 若定义了至少一个, 则忽略命令行参数, 完全以环境变量为准
# ----------------------------------------------------------------
_use_env_vars=0
if [[ -n "${_MYIP_}" || -n "${_MYPORT_}" || -n "${_MYDOMAIN_}" || -n "${_MYUUID_}" ]]; then
    _use_env_vars=1
fi

if [[ $_use_env_vars -eq 1 ]]; then
    # ---- 环境变量模式 ----
    echo -e "$cyan[环境变量模式] 检测到环境变量, 忽略命令行参数.$none"
    echo "----------------------------------------------------------------"

    # _MYIP_: 根据IP判断 netstack, 并设置 ip
    if [[ -n "${_MYIP_}" ]]; then
        ip="${_MYIP_}"
        # 简单判断是否含有 ":" 来区分 IPv6 / IPv4
        if [[ "${ip}" == *:* ]]; then
            netstack=6
        else
            netstack=4
        fi
    else
        # 未定义 _MYIP_, 沿用自动探测逻辑
        if [[ -n "$IPv4" ]]; then
            netstack=4
            ip=${IPv4}
        elif [[ -n "$IPv6" ]]; then
            netstack=6
            ip=${IPv6}
        else
            warn "没有获取到公共IP"
        fi
    fi

    # _MYPORT_: 端口, 默认 443
    if [[ -n "${_MYPORT_}" ]]; then
        port="${_MYPORT_}"
    else
        port=443
    fi

    # _MYDOMAIN_: 域名, 未指定时自动测速优选干净 SNI
    if [[ -n "${_MYDOMAIN_}" ]]; then
        domain=$(normalize_sni_domain "${_MYDOMAIN_}")
        if is_risky_sni "$domain"; then
            warn "警告: ${domain} 命中 Xray 提示的高风险域名名单, 建议换用其他域名."
        fi
    else
        select_best_sni
        domain="$SELECTED_SNI"
    fi

    # _MYUUID_: UUID, 默认使用真随机 UUID
    if [[ -n "${_MYUUID_}" ]]; then
        uuid="${_MYUUID_}"
    else
        uuid="${default_uuid}"
    fi

    echo -e "$yellow netstack  = ${cyan}${netstack}${none}"
    echo -e "$yellow 本机IP    = ${cyan}${ip}${none}"
    echo -e "$yellow 端口 (Port)= ${cyan}${port}${none}"
    echo -e "$yellow 用户ID (User ID / UUID) = $cyan${uuid}${none}"
    echo -e "$yellow SNI       = ${cyan}${domain}${none}"
    echo "----------------------------------------------------------------"

elif [ $# -ge 1 ]; then
    # ---- 命令行参数模式 ----
    # 第1个参数是搭在ipv4还是ipv6上
    case ${1} in
    4)
        netstack=4
        ip=${IPv4}
        ;;
    6)
        netstack=6
        ip=${IPv6}
        ;;
    *) # initial
        if [[ -n "$IPv4" ]]; then  # 检查是否获取到IP地址
            netstack=4
            ip=${IPv4}
        elif [[ -n "$IPv6" ]]; then  # 检查是否获取到IP地址
            netstack=6
            ip=${IPv6}
        else
            warn "没有获取到公共IP"
        fi
        ;;
    esac

    # 第2个参数是port
    port=${2}
    if [[ -z $port ]]; then
      port=443
    fi

    # 第3个参数是域名, 未指定时自动测速优选干净 SNI
    domain=${3}
    if [[ -z $domain ]]; then
      select_best_sni
      domain="$SELECTED_SNI"
    else
      domain=$(normalize_sni_domain "$domain")
      if is_risky_sni "$domain"; then
        warn "警告: ${domain} 命中 Xray 提示的高风险域名名单, 建议换用其他域名."
      fi
    fi

    # 第4个参数是UUID
    uuid=${4}
    if [[ -z $uuid ]]; then
        uuid=${default_uuid}
    fi

    echo -e "$yellow netstack = ${cyan}${netstack}${none}"
    echo -e "$yellow 本机IP = ${cyan}${ip}${none}"
    echo -e "$yellow 端口 (Port) = ${cyan}${port}${none}"
    echo -e "$yellow 用户ID (User ID / UUID) = $cyan${uuid}${none}"
    echo -e "$yellow SNI = ${cyan}${domain}${none}"
    echo "----------------------------------------------------------------"
fi

pause

# 准备工作
apt update
apt install -y curl wget sudo jq qrencode net-tools lsof

# Xray官方脚本 安装
echo
# echo -e "${yellow}Xray官方脚本安装 v25.10.15 版本$none"
echo -e "${yellow}Xray官方脚本安装最新版本$none"
echo "----------------------------------------------------------------"
# bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install --version v25.10.15
bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install

# 更新 geodata
bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install-geodata

find_xray_bin

# 如果前面内核未生成默认 UUID, 使用本地 xray uuid 真随机生成
if [[ -z "$default_uuid" ]]; then
  default_uuid=$("$XRAY_BIN" uuid)
fi
if [[ ( $_use_env_vars -eq 1 || $# -ge 1 ) && -z "$uuid" ]]; then
  uuid="${default_uuid}"
fi

# 如果脚本带参数或环境变量执行的, 要在安装了xray之后再生成随机私钥公钥与ShortID
if [[ -n "$uuid" ]]; then
  # 使用 Xray 内置加密随机数直接生成 x25519 公私钥
  if ! generate_x25519_keys ""; then
    warn "生成 x25519 公私钥失败! 请检查 Xray 是否正确安装."
    exit 1
  fi
  private_key="$X25519_PRIV"
  public_key="$X25519_PUB"

  # 使用本地 /dev/urandom 生成 16 位十六进制随机 ShortID
  shortid=$(od -An -tx1 -N8 /dev/urandom | tr -d ' \n')

  echo
  echo "私钥公钥要在安装xray之后才可以生成"
  echo -e "$yellow 私钥 (PrivateKey) = ${cyan}${private_key}${none}"
  echo -e "$yellow 公钥 (PublicKey) = ${cyan}${public_key}${none}"
  echo -e "$yellow ShortId = ${cyan}${shortid}${none}"
  echo "----------------------------------------------------------------"
fi

# 打开BBR
echo
echo -e "$yellow打开BBR$none"
echo "----------------------------------------------------------------"
sudo touch /etc/sysctl.d/99-bbr.conf
sudo sed -i '/^net\.core\.default_qdisc/d' /etc/sysctl.d/99-bbr.conf
sudo sed -i '/^net\.ipv4\.tcp_congestion_control/d' /etc/sysctl.d/99-bbr.conf
echo 'net.core.default_qdisc=fq' | sudo tee -a /etc/sysctl.d/99-bbr.conf
echo 'net.ipv4.tcp_congestion_control=bbr' | sudo tee -a /etc/sysctl.d/99-bbr.conf
echo 'tcp_bbr' | sudo tee /etc/modules-load.d/bbr.conf
sudo sysctl --system

# 旧写法
# sed -i '/net.ipv4.tcp_congestion_control/d' /etc/sysctl.conf
# sed -i '/net.core.default_qdisc/d' /etc/sysctl.conf
# echo "net.ipv4.tcp_congestion_control = bbr" >>/etc/sysctl.conf
# echo "net.core.default_qdisc = fq" >>/etc/sysctl.conf
# sysctl -p >/dev/null 2>&1

# 配置 VLESS_Reality 模式, 需要:端口, UUID, x25519公私钥, 目标网站
echo
echo -e "$yellow配置 VLESS_Reality 模式$none"
echo "----------------------------------------------------------------"

# 网络栈
if [[ -z $netstack ]]; then
  echo
  echo -e "如果你的小鸡是${magenta}双栈(同时有IPv4和IPv6的IP)${none}，请选择你把Xray搭在哪个'网口'上"
  echo "如果你不懂这段话是什么意思, 请直接回车"
  read -p "$(echo -e "Input ${cyan}4${none} for IPv4, ${cyan}6${none} for IPv6:") " netstack

  if [[ $netstack == "4" ]]; then
    ip=${IPv4}
  elif [[ $netstack == "6" ]]; then
    ip=${IPv6}
  else
    if [[ -n "$IPv4" ]]; then
      ip=${IPv4}
      netstack=4
    elif [[ -n "$IPv6" ]]; then
      ip=${IPv6}
      netstack=6
    else
      warn "没有获取到公共IP"
    fi
  fi
fi

# 端口
if [[ -z $port ]]; then
  default_port=443
  while :; do
    read -p "$(echo -e "请输入端口 [${magenta}1-65535${none}] Input port (默认Default ${cyan}${default_port}$none):")" port
    [ -z "$port" ] && port=$default_port
    case $port in
    [1-9] | [1-9][0-9] | [1-9][0-9][0-9] | [1-9][0-9][0-9][0-9] | [1-5][0-9][0-9][0-9][0-9] | 6[0-4][0-9][0-9][0-9] | 65[0-4][0-9][0-9] | 655[0-3][0-5])
      echo
      echo
      echo -e "$yellow 端口 (Port) = ${cyan}${port}${none}"
      echo "----------------------------------------------------------------"
      echo
      break
      ;;
    *)
      error
      ;;
    esac
  done
fi

# Xray UUID
if [[ -z $uuid ]]; then
  while :; do
    echo -e "请输入 "$yellow"UUID"$none" "
    read -p "$(echo -e "(默认ID: ${cyan}${default_uuid}$none):")" uuid
    [ -z "$uuid" ] && uuid=$default_uuid
    if [[ "$uuid" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
        echo
        echo
        echo -e "$yellow UUID = $cyan$uuid$none"
        echo "----------------------------------------------------------------"
        echo
        break
    else
        error
    fi
  done
fi

# x25519公私钥
if [[ -z $private_key || -z $public_key ]]; then
  if [[ -n $private_key && -z $public_key ]]; then
    # 已有私钥但缺少公钥时, 直接从私钥推导公钥
    if generate_x25519_keys "${private_key}"; then
      private_key="$X25519_PRIV"
      public_key="$X25519_PUB"
    else
      warn "根据已有私钥推导公钥失败, 将重新生成 x25519 公私钥"
      private_key=""
    fi
  fi

  if [[ -z $private_key || -z $public_key ]]; then
    # 使用 Xray 内置加密随机数直接生成默认 x25519 公私钥
    if ! generate_x25519_keys ""; then
      warn "生成 x25519 公私钥失败! 请检查 Xray 是否正确安装."
      exit 1
    fi
    default_private_key="$X25519_PRIV"
    default_public_key="$X25519_PUB"

    while :; do
      echo -e "请输入 "$yellow"x25519 Private Key"$none" x25519私钥 :"
      read -p "$(echo -e "(默认私钥 Private Key: ${cyan}${default_private_key}$none):")" private_key
      if [[ -z "$private_key" ]]; then
        private_key=$default_private_key
        public_key=$default_public_key
        break
      else
        if generate_x25519_keys "${private_key}"; then
          private_key="$X25519_PRIV"
          public_key="$X25519_PUB"
          break
        else
          error
        fi
      fi
    done
  fi

  echo
  echo
  echo -e "$yellow 私钥 (PrivateKey) = ${cyan}${private_key}$none"
  echo -e "$yellow 公钥 (PublicKey) = ${cyan}${public_key}$none"
  echo "----------------------------------------------------------------"
  echo
fi

# ShortID
if [[ -z $shortid ]]; then
  default_shortid=$(od -An -tx1 -N8 /dev/urandom | tr -d ' \n')
  while :; do
    echo -e "请输入 "$yellow"ShortID"$none" :"
    read -p "$(echo -e "(默认ShortID: ${cyan}${default_shortid}$none):")" shortid
    [ -z "$shortid" ] && shortid=$default_shortid
    if [[ ! "$shortid" =~ ^([0-9a-fA-F]{2}){1,8}$ ]]; then
      error
      continue
    else
      echo
      echo
      echo -e "$yellow ShortID = ${cyan}${shortid}$none"
      echo "----------------------------------------------------------------"
      echo
      break
    fi
  done
fi

# 目标网站
if [[ -z $domain ]]; then
  select_best_sni
  default_domain="$SELECTED_SNI"
  echo -e "请输入一个 ${magenta}合适的域名${none} Input the domain (直接回车使用自动优选)"
  read -p "$(echo -e "(默认自动优选 Default: ${cyan}${default_domain}$none): ")" domain
  if [[ -z "$domain" ]]; then
    domain="$default_domain"
  else
    domain=$(normalize_sni_domain "$domain")
    if is_risky_sni "$domain"; then
      warn "警告: ${domain} 命中 Xray 提示的高风险域名名单 (microsoft/apple/icloud/.cn/.ru/.ir), 建议换用其他域名."
    fi
    if ms=$(probe_sni_domain "$domain"); then
      echo -e "${green}域名体检通过: ${cyan}${domain}${none} (支持 TLS 1.3 + HTTP/2, 握手 ${ms}ms)"
    else
      warn "提示: ${domain} 未通过 TLS 1.3 + HTTP/2 无跳转检测, 如连接异常可用 install.sh sni 随时更换."
    fi
  fi

  echo
  echo
  echo -e "$yellow SNI = ${cyan}$domain$none"
  echo "----------------------------------------------------------------"
  echo
fi

# 配置config.json
echo
echo -e "$yellow 配置 /usr/local/etc/xray/config.json $none"
echo "----------------------------------------------------------------"
cat > /usr/local/etc/xray/config.json <<-EOF
{
  "log": {
    "access": "/var/log/xray/access.log",
    "error": "/var/log/xray/error.log",
    "loglevel": "warning"
  },
  "inbounds": [
    {
      "listen": "0.0.0.0",
      "port": ${port},
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "${uuid}",
            "flow": "xtls-rprx-vision"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "${domain}:443",
          "xver": 0,
          "serverNames": ["${domain}"],
          "privateKey": "${private_key}",
          "shortIds": ["${shortid}"]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls", "quic"],
        "routeOnly": true
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct"
    },
    {
      "protocol": "freedom",
      "streamSettings": {
        "sockopt": {
          "domainStrategy": "UseIPv4"
        }
      },
      "tag": "force-ipv4"
    },
    {
      "protocol": "freedom",
      "streamSettings": {
        "sockopt": {
          "domainStrategy": "UseIPv6"
        }
      },
      "tag": "force-ipv6"
    },
    {
      "protocol": "socks",
      "settings": {
        "address": "127.0.0.1",
        "port": 40000
      },
      "tag": "socks5-warp"
    },
    {
      "protocol": "freedom",
      "settings": {
        "firewall": [
          {
            "action": "block"
          }
        ]
      },
      "tag": "block"
    }
  ],
  "dns": {
    "servers": [
      "8.8.8.8",
      "1.1.1.1",
      "2001:4860:4860::8888",
      "2606:4700:4700::1111",
      "localhost"
    ]
  },
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {
        "type": "field",
        "ip": ["geoip:private"],
        "outboundTag": "block"
      }
    ]
  }
}
EOF

# 修正配置文件与日志目录属主, 避免以 root 校验配置时生成 root:root 0600 日志文件导致 xray 用户无权启动
if id xray >/dev/null 2>&1; then
    chown 0:xray /usr/local/etc/xray/config.json
    chmod 640 /usr/local/etc/xray/config.json
    mkdir -p /var/log/xray
    chown -R xray:xray /var/log/xray
fi

# 测试配置文件
echo
echo -e "$yellow测试 Xray 配置文件$none"
echo "----------------------------------------------------------------"
find_xray_bin
if id xray >/dev/null 2>&1 && command -v sudo >/dev/null 2>&1; then
    if ! sudo -u xray "$XRAY_BIN" run -test -c /usr/local/etc/xray/config.json; then
        warn "Xray 配置文件校验失败! 请检查 /usr/local/etc/xray/config.json"
        exit 1
    fi
else
    if ! "$XRAY_BIN" run -test -c /usr/local/etc/xray/config.json; then
        warn "Xray 配置文件校验失败! 请检查 /usr/local/etc/xray/config.json"
        exit 1
    fi
fi
if id xray >/dev/null 2>&1; then
    chown -R xray:xray /var/log/xray
fi

# 重启 Xray
echo
echo -e "$yellow重启 Xray$none"
echo "----------------------------------------------------------------"
restart_xray
sleep 1
if command -v systemctl >/dev/null 2>&1; then
    if ! systemctl is-active --quiet xray; then
        warn "Xray 启动失败! 最近日志如下:"
        journalctl -u xray -n 20 --no-pager || true
        exit 1
    fi
fi

# 指纹FingerPrint
# fingerprint="random"
fingerprint="chrome"

# SpiderX
spiderx=""

echo
echo "---------- Xray 配置信息 -------------"
echo -e "$green ---提示..这是 VLESS Reality 服务器配置--- $none"
echo -e "$yellow 地址 (Address) = $cyan${ip}$none"
echo -e "$yellow 端口 (Port) = ${cyan}${port}${none}"
echo -e "$yellow 用户ID (User ID / UUID) = $cyan${uuid}$none"
echo -e "$yellow 流控 (Flow) = ${cyan}xtls-rprx-vision${none}"
echo -e "$yellow 加密 (Encryption) = ${cyan}none${none}"
echo -e "$yellow 传输协议 (Network) = ${cyan}tcp$none"
echo -e "$yellow 伪装类型 (header type) = ${cyan}none$none"
echo -e "$yellow 底层传输安全 (TLS) = ${cyan}reality$none"
echo -e "$yellow SNI = ${cyan}${domain}$none"
echo -e "$yellow 指纹 (Fingerprint) = ${cyan}${fingerprint}$none"
echo -e "$yellow 公钥 (PublicKey) = ${cyan}${public_key}$none"
echo -e "$yellow ShortId = ${cyan}${shortid}$none"
echo -e "$yellow SpiderX = ${cyan}${spiderx}$none"
echo
echo "---------- VLESS Reality URL ----------"
if [[ $netstack == "6" ]]; then
  ip=[$ip]
fi
vless_reality_url="vless://${uuid}@${ip}:${port}?flow=xtls-rprx-vision&encryption=none&type=tcp&security=reality&sni=${domain}&fp=${fingerprint}&pbk=${public_key}&sid=${shortid}&spx=${spiderx}#VLESS_R_${ip}"
echo -e "${cyan}${vless_reality_url}${none}"
echo
sleep 3
echo "以下两个二维码完全一样的内容"
qrencode -t UTF8 "$vless_reality_url"
qrencode -t ANSI "$vless_reality_url"
echo
echo "---------- END -------------"
echo "以上节点信息保存在 ~/_vless_reality_url_ 中"

# 节点信息保存到文件中 (仅当前用户可读)
(
    umask 077
    echo "$vless_reality_url" > ~/_vless_reality_url_
    chmod 600 ~/_vless_reality_url_
    echo "以下两个二维码完全一样的内容" >> ~/_vless_reality_url_
    qrencode -t UTF8 "$vless_reality_url" >> ~/_vless_reality_url_
    qrencode -t ANSI "$vless_reality_url" >> ~/_vless_reality_url_
)

# 如果是 IPv6 小鸡，用 WARP 创建 IPv4 出站
if [[ $netstack == "6" ]]; then
    echo
    echo -e "$yellow这是一个 IPv6 小鸡，用 WARP 创建 IPv4 出站$none"
    echo "Telegram电报是直接访问IPv4地址的, 需要IPv4出站的能力"
    echo "----------------------------------------------------------------"
    pause

    # 安装 WARP IPv4
    curl -LO https://gitlab.com/fscarmen/warp/-/raw/main/menu.sh
    yes "" | bash menu.sh 4

    # 重启 Xray
    echo
    echo -e "$yellow重启 Xray$none"
    echo "----------------------------------------------------------------"
    restart_xray

# 如果是 IPv4 小鸡，用 WARP 创建 IPv6 出站
elif  [[ $netstack == "4" ]]; then
    echo
    echo -e "$yellow这是一个 IPv4 小鸡，用 WARP 创建 IPv6 出站$none"
    echo -e "有些热门小鸡用原生的IPv4出站访问Google需要通过人机验证, 可以通过修改config.json指定google流量走WARP的IPv6出站解决"
    echo -e "群组: ${cyan} https://t.me/+q5WPfGjtwukyZjhl ${none}"
    echo -e "教程: ${cyan} https://zelikk.blogspot.com/2022/03/racknerd-v2ray-cloudflare-warp--ipv6-google-domainstrategy-outboundtag-routing.html ${none}"
    echo -e "视频: ${cyan} https://youtu.be/Yvvm4IlouEk ${none}"
    echo "----------------------------------------------------------------"
    pause

    # 安装 WARP IPv6
    curl -LO https://gitlab.com/fscarmen/warp/-/raw/main/menu.sh
    yes "" | bash menu.sh 6

    # 重启 Xray
    echo
    echo -e "$yellow重启 Xray$none"
    echo "----------------------------------------------------------------"
    restart_xray

fi

echo
echo "节点信息保存在 ~/_vless_reality_url_ 中"
