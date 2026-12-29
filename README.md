# xray-vless-reality
Xray, VLESS_Reality模式 极简一键脚本

# 说明 
这个一键脚本超级简单。有效语句8行(其中BBR 5行, 安装Xray 1行, 生成x25519公私钥 1行，生成UUID 1行)+Xray配置文件69行(其中你需要修改4行), 其它都是用来检验小白输入错误参数或者搭建条件不满足的。

你如果不放心开源的脚本，你可以自己执行那8行有效语句，再修改配置文件中的4行，也能达到一样的效果。

Reality底层是TCP直连，如果你的VPS已经被墙，那肯定用不了。出门左转 https://github.com/crazypeace/v2ray_wss

# 一键安装
```
apt update
apt install -y curl
```
```
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh)
```
> Fork 自 [crazypeace/xray-vless-reality](https://github.com/crazypeace/xray-vless-reality)，已适配最新 Xray-core v26.x 配置格式并修复 `PublicKey` 获取问题。

脚本中很大部分都是在校验用户的输入。其实照着下面的步骤自己配置就行了。

# 具体手搓步骤 (点击展开)
<details>
    <summary>(点击展开)</summary>

# 打开BBR
```
sed -i '/net.ipv4.tcp_congestion_control/d' /etc/sysctl.conf
sed -i '/net.core.default_qdisc/d' /etc/sysctl.conf
echo "net.ipv4.tcp_congestion_control = bbr" >>/etc/sysctl.conf
echo "net.core.default_qdisc = fq" >>/etc/sysctl.conf
sysctl -p >/dev/null 2>&1
```


# 安装Xray
source: https://github.com/XTLS/Xray-install
```
bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install
```


# 生成 x25519 公钥和私钥
```
xray x25519
```
私钥会在服务端用到，公钥会在客户端用到。


# 生成 UUID
```
xray uuid
```

# 选一个你喜欢的网站 (SNI)
比如，`learn.microsoft.com`


# 选一个你喜欢的指纹 (Fingerprint)
可选项见此：https://xtls.github.io/en/config/transport.html 不想选，就用`random`
![image](https://github.com/crazypeace/xray-vless-reality/assets/665889/89cdc776-95b4-4003-b89f-ac5a48bd1da5)


# Reality 协议中定义了 ShortId, SpiderX
个人使用可以不管，留空


# 配置 /usr/local/etc/xray/config.json
```
{ // VLESS + Reality
  "log": {
    "loglevel": "warning"
  },
  "inbounds": [
    {
      "listen": "0.0.0.0",
      "port": 443,    // 理论上可以随便改，不过从访问梯子的行为上，我个人认为使用443比较合适
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "你的UUID",    // ***改这里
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
          "dest": "你喜欢的网站:443",    // ***如 learn.microsoft.com:443
          "xver": 0,
          "serverNames": ["你喜欢的网站"],    //***如 learn.microsoft.com
          "privateKey": "你的**私钥**",    // ***改这里
          "shortIds": [""]    // 可以留空
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls"
        ]
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct"
    },
    {
      "protocol": "blackhole",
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
```

# 客户端参数配置
脚本最后会输出VLESS链接，方便你导入翻墙客户端。

如果你是手搓自建，请参考下图配置。特别需要注意的是，客户端用的是**公钥**。和服务端用的**私钥**不一样。
![image](https://github.com/crazypeace/xray-vless-reality/assets/665889/52a943aa-ba8b-4a4a-a7ca-21c75807d678)

如果你是手搓VLESS链接，那么参考：https://github.com/XTLS/Xray-core/discussions/716
如 `vless://${xray_id}@${ip}:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${domain}&fp=${fingerprint}&pbk=${public_key}&type=tcp#VLESS_R_${ip}`

# 如果是 IPv6 only 的小鸡，用 WARP 添加 IPv4 出站能力
```
bash <(curl -L git.io/warp.sh) 4
```

</details>

# Uninstall (一键彻底卸载)
```
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh) uninstall
```
如需跳过回车确认直接卸载：
```
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh) uninstall -y
```
*(会自动停止并清理 Xray 程序/服务/配置/日志/geodata/`xray` 专用系统用户、`~/_vless_reality_url_` 以及本脚本写入的 BBR 配置，保留 `curl`/`wget`/`sudo`/`jq` 等基础系统工具，卸载后可直接重新一键部署。)*

# 一键更换 SNI（保留原有 UUID / 端口 / 公私钥不变）
自动测速优选一个干净的 TLS 1.3 + HTTP/2 域名并切换：
```
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh) sni
```
或者手动指定新域名（自动体检 TLS 1.3 + HTTP/2，失败自动回滚）：
```
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh) sni www.example.com
```

# 一键添加 / 移除 Shadowsocks 落地入站（适合链式代理）
在现有 Xray 上追加一个 Shadowsocks 入站（默认端口 `28443`、加密 `aes-256-gcm`、自动随机强密码，输出 `ss://` 链接与二维码，绝不影响现有 VLESS REALITY `443`）：
```
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh) ss
```
如需自定义端口、加密方式或密码（用法：`ss [端口] [加密方式] [密码]`）：
```
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh) ss 28443
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh) ss 28443 2022-blake3-aes-128-gcm
```
一键单独移除 Shadowsocks 入站（保留 VLESS REALITY）：
```
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh) ss-remove
```

# 私货
对于喜欢V2rayN PAC模式的朋友，欢迎使用支持Reality的 [v2rayN-3.29-VLESS](https://github.com/crazypeace/v2rayN-3.29-VLESS)
![image](https://github.com/crazypeace/xray-vless-reality/assets/665889/c45c11a1-e326-4c70-9c55-8ec45608c472)

# 脚本支持带参数运行
```
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh) <netstack> [port] [domain] [UUID]
```

其中, 

`netstack` 6 表示 IPv6 入站; 4 表示 IPv4 入站.

`port` 端口. 不写的话, 默认443

`domain` 你指定的网站域名. **不写的话, 自动从干净候选池实测 TLS 1.3 + HTTP/2 延迟并优选最佳 SNI**

`UUID` 你的UUID. 不写的话, 本地真随机生成

例如,
```
# 懒人一键部署 (IPv4 + 443 端口 + 自动优选 SNI + 自动随机 UUID/密钥)
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh) 4
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh) 6
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh) 6 443
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh) 6 443 www.amazon.com
bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/install.sh) 6 443 www.amazon.com 1b0b723f-0544-4f9c-8df8-2b8975c5e47a
```

# 脚本支持用环境变量设置参数
当定义了至少一个环境变量后, 参数就被忽略, 以环境变量为准  
当定义了至少一个环境变量后, 跳过交互式流程, 未设置的参数使用默认值  

你可以设置长期有效的环境变量, 如  
```
export _MYIP_=1.2.3.4
export _MYPORT_=8443
export _MYDOMAIN_=example.com
export _MYUUID_=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
bash install.sh
```

你也可以使用只在脚本执行时有效的环境变量, 如  
```
_MYIP_="1.2.3.4" bash install.sh
```

# Hysteria 2 独立一键脚本（UDP 443，可与 Xray TCP 443 共存）
如果晚高峰丢包严重、需要 UDP 抗丢包备用节点，可单独部署 Hysteria 2（与 `install.sh` 的 Xray 服务完全独立，互不干扰；**请先在云安全组放行对应的 UDP 端口**）：

- **交互式一键安装**（支持无域名自签 / 有域名 ACME 真证书 / 原生 UDP 端口跳跃）：
  ```
  bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/hy2.sh)
  ```
- **懒人一键安装**（IPv4 + UDP 443 + 本地自签证书 + 随机密码）：
  ```
  bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/hy2.sh) 4
  ```
- **开启原生端口跳跃**（例如监听 UDP `20000-50000`，需安全组放行 `UDP 20000-50000`）：
  ```
  bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/hy2.sh) 4 20000-50000
  ```
- **一键彻底卸载 Hysteria 2**（绝不影响现有 Xray 服务）：
  ```
  bash <(curl -fsSL https://github.com/lvtuwjl/xray-vless-reality/raw/main/hy2.sh) uninstall
  ```

# 用你的STAR告诉我这个Repo对你有用 Welcome STARs! :)
[![Stargazers over time](https://starchart.cc/crazypeace/xray-vless-reality.svg)](https://starchart.cc/crazypeace/xray-vless-reality)
