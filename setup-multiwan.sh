#!/bin/sh
# =============================================================================
# 京东云无线宝 亚瑟 (RE-SS-01) 双WAN + IPv6 一键配置脚本  v3
# 适用固件:
#   - 本包附带 OpenWrt snapshot 官方版 (已内置 mwan3/curl/LuCI中文/nlbwmon/statistics)
#   - 社区 NSS 固件 (uiYzzi JDCloud-Portable / shookgao ImmortalWrt-NSS / eze-root JDC-Arthur 等,
#     脚本会自动检测并用 apk/opkg 补装 mwan3)
# 线路模型 (v3):
#   - wan  口(原WAN口)  = 联通 PPPoE + IPv6 (wan6, DHCPv6-PD)
#   - lan1 口(移出br-lan) = 电信 DHCP (电信光猫保持路由模式, 无需改桥接) + IPv6 尽力而为(wan2_6)
#   - lan2/lan3 留在 LAN 桥, 下挂交换机/AP
# 用法:
#   1. 修改下方变量
#   2. scp 到路由器:  scp setup-multiwan.sh root@192.168.1.1:/tmp/
#   3. 登录执行:      ssh root@192.168.1.1 "sh /tmp/setup-multiwan.sh"
# 注意:
#   - 执行后 LAN IP 会改变, SSH 会断开, 属正常现象; 之后用浏览器访问 http://新IP
#   - 电信侧是双重 NAT(光猫NAT+本机NAT): 建议在电信光猫里给本网关 wan2 的 MAC 绑定静态 IP,
#     再对该 IP 开 DMZ, 可减一层 NAT、改善入站/NAT 类型
#   - 电信光猫 LAN 网段不能与 192.168.10.0/24 (本网关 LAN) 相同, 冲突时改光猫或改本脚本 LAN_IP
# =============================================================================
set -e

# ========== 请修改这里 ==========
LAN_IP="192.168.10.1"      # 路由器新 LAN IP (避开光猫网段, 如 192.168.1.x/192.168.68.x)
LAN_MASK="255.255.255.0"
WAN1_USER=""               # 联通宽带账号 (PPPoE)
WAN1_PASS=""               # 联通宽带密码
# 电信为 DHCP 接入(光猫路由模式), 无需账号密码
# ================================

[ "$(id -u)" = "0" ] || { echo "请用 root 执行"; exit 1; }
command -v uci >/dev/null 2>&1 || { echo "找不到 uci —— 请确认这是 OpenWrt 系统"; exit 1; }
[ -n "$(uci -q get network.lan)" ] || { echo "尚未完成首次启动配置, 请先进一次系统再运行"; exit 1; }
[ -n "$WAN1_USER" ] && [ -n "$WAN1_PASS" ] || { echo "请先在脚本开头填写联通 PPPoE 账号密码"; exit 1; }

echo "[1/8] 备份 /etc/config ..."
cp -a /etc/config "/etc/config.bak.$(date +%Y%m%d-%H%M%S)"

echo "[2/8] 配置 LAN (IP=$LAN_IP, 桥=lan2+lan3, ip6assign=60) ..."
uci set network.lan.ipaddr="$LAN_IP"
uci set network.lan.netmask="$LAN_MASK"
uci set network.lan.ip6assign="60"
# 找到 br-lan 桥设备段
BR=""
for s in $(uci -q show network | sed -n 's/^network\.\([^.@]*\)=.*/\1/p' | sort -u); do
  if [ "$(uci -q get network.$s.type)" = "device" ] && [ "$(uci -q get network.$s.name)" = "br-lan" ]; then
    BR="$s"
  fi
done
[ -n "$BR" ] || { echo "错误: 找不到 br-lan 设备段"; exit 1; }
uci -q del_list network.$BR.ports=lan1
for p in lan2 lan3; do
  uci -q show network.$BR.ports | grep -q "$p" || uci add_list network.$BR.ports=$p
done

echo "[3/8] 配置 WAN1 = 联通 PPPoE (wan 口) ..."
uci set network.wan.proto="pppoe"
uci set network.wan.username="$WAN1_USER"
uci set network.wan.password="$WAN1_PASS"

echo "[4/8] 配置 WAN2 = 电信 DHCP (lan1 口, 光猫路由模式分配地址) ..."
uci -q delete network.wan2
uci set network.wan2="interface"
uci set network.wan2.device="lan1"
uci set network.wan2.proto="dhcp"

echo "[5/8] 配置 IPv6 (wan6=PPPoE侧DHCPv6-PD; wan2_6=DHCP侧尽力而为) ..."
# wan6 跟随 wan: pppoe-wan 网口由 netifd 拨号成功后创建;
# 设备尚未存在时 netifd 会等待, 出现后自动在该网口启动 DHCPv6 客户端
uci -q delete network.wan6
uci set network.wan6=interface
uci set network.wan6.proto="dhcpv6"
uci set network.wan6.device="pppoe-wan"
uci set network.wan6.reqaddress="try"
uci set network.wan6.reqprefix="auto"
# wan2_6: 电信侧在光猫路由模式之后, v6 能否下发取决于光猫;
# 拿不到地址时 mwan3 会自动把 wan2_6 判 offline, v6 退回联通单线, 不影响 v4
uci -q delete network.wan2_6
uci set network.wan2_6=interface
uci set network.wan2_6.proto="dhcpv6"
uci set network.wan2_6.device="lan1"
uci set network.wan2_6.reqaddress="try"
uci set network.wan2_6.reqprefix="auto"
# LAN: odhcpd 发布 RA/DHCPv6 (前缀来自 wan6 委派); 若运营商只委派 /64, 把上面 ip6assign 改成 64
uci set dhcp.lan.ra="server"
uci set dhcp.lan.dhcpv6="server"

echo "[6/8] 防火墙: wan2 入 wan 区域 + 开启 flow offloading 转发加速 ..."
FZ=""
for s in $(uci -q show firewall | sed -n 's/^firewall\.\([^.@]*\)=.*/\1/p' | sort -u); do
  [ "$(uci -q get firewall.$s.name)" = "wan" ] && FZ="$s"
done
if [ -z "$FZ" ]; then
  i=0
  while [ $i -lt 8 ]; do
    if [ "$(uci -q get firewall.@zone[$i].name)" = "wan" ]; then FZ="@zone[$i]"; fi
    i=$((i+1))
  done
fi
if [ -n "$FZ" ]; then
  uci -q show firewall.$FZ.network | grep -q wan2 || uci add_list firewall.$FZ.network=wan2
  echo "      已加入区域: $FZ"
else
  echo "      警告: 未找到 wan 防火墙区域, 请稍后手动把 wan2 加入 wan 区域"
fi
# 软件快转(NAT 吞吐显著提升; NSS 固件上两者可共存). 注意: 与 SQM/QoS 互斥, 开 SQM 需关掉此项
uci set firewall.@defaults[0].flow_offloading='1'

echo "[7/8] 确保 mwan3 已安装并写入配置 (v4+v6 双线均衡/主备/单线策略) ..."
if ! command -v mwan3hotplug >/dev/null 2>&1 && [ ! -x /etc/init.d/mwan3 ]; then
  echo "      未检测到 mwan3, 尝试自动安装 ..."
  if command -v apk >/dev/null 2>&1; then
    apk add mwan3 2>&1 | tail -2 || { echo "apk 安装失败, 请手动: apk add mwan3"; exit 1; }
  elif command -v opkg >/dev/null 2>&1; then
    opkg update >/dev/null 2>&1 || true
    opkg install mwan3 2>&1 | tail -2 || { echo "opkg 安装失败, 请手动: opkg install mwan3"; exit 1; }
  else
    echo "      错误: 找不到 apk/opkg, 请手动安装 mwan3 后重跑"; exit 1
  fi
fi
cat > /etc/config/mwan3 <<'MWAN3EOF'
# 亚瑟双WAN mwan3 配置 (由 setup-multiwan.sh v3 生成)
# 文档: https://openwrt.org/docs/guide-user/network/wan/multiwan/mwan3
# 默认"双线均衡(v4+v6)"; 探测用国内目标, 避免境外误判
config globals 'globals'
	option mmx_mask '0x3F00'

config interface 'wan'
	option enabled '1'
	list track_ip '223.5.5.5'
	list track_ip '119.29.29.29'
	option family 'ipv4'
	option reliability '2'

config interface 'wan6'
	option enabled '1'
	list track_ip '2400:3200:baba::1'
	list track_ip '2402:4e00::'
	option family 'ipv6'
	option reliability '2'

config interface 'wan2'
	option enabled '1'
	list track_ip '223.5.5.5'
	list track_ip '119.29.29.29'
	option family 'ipv4'
	option reliability '2'

config interface 'wan2_6'
	option enabled '1'
	list track_ip '2400:3200:baba::1'
	list track_ip '2402:4e00::'
	option family 'ipv6'
	option reliability '2'

# --- 成员: 均衡用 (同 metric 同 weight) ---
config member 'wan_bal'
	option interface 'wan'
	option metric '1'
	option weight '3'

config member 'wan2_bal'
	option interface 'wan2'
	option metric '1'
	option weight '3'

config member 'wan6_bal'
	option interface 'wan6'
	option metric '1'
	option weight '3'

config member 'wan2_6_bal'
	option interface 'wan2_6'
	option metric '1'
	option weight '3'

# --- 成员: 主备用 (wan 主 metric1, wan2 备 metric2) ---
config member 'wan_fo'
	option interface 'wan'
	option metric '1'
	option weight '3'

config member 'wan2_fo'
	option interface 'wan2'
	option metric '2'
	option weight '3'

config member 'wan6_fo'
	option interface 'wan6'
	option metric '1'
	option weight '3'

config member 'wan2_6_fo'
	option interface 'wan2_6'
	option metric '2'
	option weight '3'

# --- 成员: 单线策略用 ---
config member 'wan_only_m'
	option interface 'wan'
	option metric '1'
	option weight '3'

config member 'wan6_only_m'
	option interface 'wan6'
	option metric '1'
	option weight '3'

config member 'wan2_only_m'
	option interface 'wan2'
	option metric '1'
	option weight '3'

config member 'wan2_6_only_m'
	option interface 'wan2_6'
	option metric '1'
	option weight '3'

# --- 策略 ---
config policy 'balanced'
	list use_member 'wan_bal'
	list use_member 'wan2_bal'
	list use_member 'wan6_bal'
	list use_member 'wan2_6_bal'

config policy 'failover'
	list use_member 'wan_fo'
	list use_member 'wan2_fo'
	list use_member 'wan6_fo'
	list use_member 'wan2_6_fo'

config policy 'wan_only'
	list use_member 'wan_only_m'
	list use_member 'wan6_only_m'

config policy 'wan2_only'
	list use_member 'wan2_only_m'
	list use_member 'wan2_6_only_m'

# --- 规则 ---
# HTTPS 带 sticky: 同一源 IP 的 443 连接固定走同一条线, 减少银行/APP 会话问题
config rule 'https'
	option sticky '1'
	option dest_port '443'
	option proto 'tcp'
	option use_policy 'balanced'

config rule 'default_rule_v4'
	option dest_ip '0.0.0.0/0'
	option use_policy 'balanced'
	option family 'ipv4'

config rule 'default_rule_v6'
	option dest_ip '::/0'
	option use_policy 'balanced'
	option family 'ipv6'

# ---- 按设备分线示例 (去掉注释并改成实际 IP 后生效) ----
# 把下载机/NAS 钉到电信线:
#config rule 'dl_to_wan2'
#	option src_ip '192.168.10.50'
#	option dest_ip '0.0.0.0/0'
#	option use_policy 'wan2_only'
#	option family 'ipv4'
#
# 把游戏机钉到联通线:
#config rule 'game_to_wan'
#	option src_ip '192.168.10.51'
#	option dest_ip '0.0.0.0/0'
#	option use_policy 'wan_only'
#	option family 'ipv4'
#
# 想整体改主备模式: 把 default_rule_v4/v6 的 use_policy 改成 'failover'
MWAN3EOF

echo "[8/8] 启用服务 (LuCI/uhttpd、mwan3、无线配置准备) ..."
uci commit
/etc/init.d/mwan3 enable 2>/dev/null || true
/etc/init.d/uhttpd enable 2>/dev/null || true
/etc/init.d/uhttpd start 2>/dev/null || true
# 无线: 若还没有设备段则生成 (之后在 LuCI → 网络 → 无线 里配置 SSID/密码)
if [ ! -s /etc/config/wireless ] || ! grep -q "wifi-device" /etc/config/wireless 2>/dev/null; then
  wifi config >/dev/null 2>&1 || true
fi

# 后台: 等几秒让 ssh 回显发完, 再重启网络 + odhcpd + mwan3 (nohup 防止 ssh 断开时被杀)
nohup sh -c '
  sleep 3
  /etc/init.d/network restart
  sleep 25
  /etc/init.d/odhcpd restart 2>/dev/null || true
  /etc/init.d/mwan3 restart 2>/dev/null || /etc/init.d/mwan3 start 2>/dev/null || true
  logger -t multiwan-setup "network + odhcpd + mwan3 restarted by setup script v3"
' >/dev/null 2>&1 &

echo ""
echo "============================================================"
echo " 配置完成! 约 3 秒后网络重启, 当前 SSH 会断开 (LAN IP 已改为 $LAN_IP)"
echo " Web 界面: http://$LAN_IP   (root + 你设置的密码)"
echo " 验证命令:"
echo "   mwan3 status          # wan/wan2（及 wan6/wan2_6）应逐渐 online"
echo "   ifstatus wan          # 联通 PPPoE 拨号状态"
echo "   ifstatus wan2         # 电信 DHCP: 应拿到电信光猫分配的内网 IP"
echo "   ifstatus wan6         # 联通 IPv6 前缀委派"
echo "   ifstatus wan2_6       # 电信 IPv6(尽力而为, 为空属正常降级)"
echo "   ping -6 -c3 2400:3200:baba::1   # 路由器 IPv6 出网测试"
echo " 建议: 到电信光猫后台给本网关 wan2 的 MAC 绑定静态 IP 并设 DMZ (减一层 NAT)"
echo " 验收: 两台设备同时测速确认双线都跑流量; 高吞吐时观察 CPU (NSS/offload 应明显更低)"
echo "============================================================"