# 亚瑟（RE-SS-01）多 WAN 的 DTS 分析与网口方案

> 本文回答三个问题：亚瑟的 4 个千兆口在硬件/固件层是怎么划分的？原生双 WAN 到底要不要改 DTS？什么情况下才必须改 DTS？
>
> **核心结论：原生双 WAN 不需要改 DTS**——把 lan1 从 br-lan 桥中移出、建独立 wan2 接口即可，纯 OpenWrt 配置（uci/LuCI）完成，同平台有官方先例。DTS 改动只属于"特殊端口角色变更"（如雅典娜 2.5G 口）这类场景。

## 1. 硬件结构：4 个网口从哪来

亚瑟的 4 个 RJ45 不是独立交换芯片堆出来的：

- **SoC**：高通 IPQ6000（市场名称；OpenWrt DTS 中 compatible 为 `qcom,ipq6018`，同一家族），内部集成 **ESS 交换单元**（`qualcomm,ipq6018-ppe`，PPE = Packet Processing Engine）+ EDMA；
- **PHY**：外挂一颗 **QCA8075**——注意它是 4 通道千兆 **PHY 封装，不是交换芯片**，二层交换由 SoC 内 ESS 完成；
- **连接关系**（来自官方 DTS `ipq6000-re-ss-01.dts`）：

| ESS 数据口 | PHY 通道（MDIO 地址） | DTS label | 角色 | 备注 |
|---|---|---|---|---|
| dp2（ethernet1） | QCA8075@1 | `lan1` | LAN | label-mac（整机参考 MAC 所在口） |
| dp3（ethernet2） | QCA8075@2 | `lan2` | LAN | |
| dp4（ethernet3） | QCA8075@3 | `lan3` | LAN | |
| dp5（ethernet4） | QCA8075@4 | `wan` | WAN | 独立路由口 |

- **ESS 硬件分组**（DTS `&switch` 节点）：`switch_lan_bmp = <(ESS_PORT2 | ESS_PORT3 | ESS_PORT4)>`（3 个 LAN 口归入硬件桥组），WAN 口单独一组；`qcom,port_phyinfo` 定义端口↔PHY 通道映射。

源码出处：[OpenWrt PR #19780](https://github.com/openwrt/openwrt/pull/19780)（官方设备支持），DTS 路径 `target/linux/qualcommax/files/arch/arm64/boot/dts/qcom/ipq6000-re-ss-01.dts`；ESS 公共定义见同目录 `ipq6018-ess.dtsi`。

## 2. 固件层的口角色划分

三层证据完全一致（原厂 = OpenWrt = 1 WAN + 3 LAN）：

1. **原厂 JDCOS**：1 WAN + 3 LAN，后台无改口角色入口；
2. **OpenWrt 官方网络脚本** `02_network`：`jdcloud,re-ss-01 → ucidef_set_interfaces_lan_wan "lan1 lan2 lan3" "wan"`；
3. **DTS**：dp 节点的 `label` 决定系统里的接口名（lan1/lan2/lan3/wan）。

哪个物理口是 WAN：看机身丝印；不确定的话逐口拔线看 link 状态即可定位（wan = dp5/PHY@4 那一路）。

## 3. 为什么原生双 WAN 不需要改 DTS

1. **同平台官方先例**：GL.iNet 官方论坛对同款 ipq60xx/ESS 平台的 GL-AX1800 给出过完全相同的做法——LuCI 里从 br-lan 取消勾选 LAN1，新建 secondwan 接口绑定该口（[原帖](https://forum.gl-inet.com/t/gl-ax1800-dual-wan/52159)）。说明该平台的软件层改口被认可可行。
2. **netifd 机制**：lan1 移出桥后仍是独立 netdev，wan2 接口直接 `option device 'lan1'` 引用；PPPoE 场景下 IPv6 客户端引用的 `pppoe-wan` 网口命名来自固件内 `ppp.sh` 的规则 `pppname="${proto:-ppp}-$config"`（proto=pppoe、config=接口名）；netifd 会等待网口出现后再启动依赖它的接口（wan6 在拨号成功前 pending，出现后自动拉起）。
3. **ESS 硬件分组位图的定位**：`switch_lan_bmp/wan_bmp` 是启动时的默认硬件加速分组，不是软件改口的禁区——标准 OpenWrt 操作（桥内移出/加入、独立接口）在其上正常完成数据面工作。
4. **因此必须实测验收**（理论小概率异常兜底）：
   - wan2 能取址（DHCP）/拨号成功（PPPoE）；
   - 双线并发跑流量（两台设备同时测速）；
   - lan1 与 LAN 侧隔离正常；
   - 若异常 → 回退方案：**单臂 VLAN**（管理型交换机把两条线各打一个 VLAN trunk 进 wan 口，OpenWrt 建 `wan.10`/`wan.20` 子接口分别拨号；代价是两线共享一个千兆口，总和 ≤1Gbps）。

## 4. 什么情况下才必须改 DTS

只有**特殊端口的硬件路径变更**才需要，典型例子是雅典娜（AX6600）：把 2.5G 口（qca8081，走不同 PHY 路径）改作 LAN 并与 WAN1 交换——做法是编辑 DTS 的 `switch_lan_bmp`/`switch_wan_bmp` 位图 + 交换 dp 节点 `label`，然后重编固件（[参考文章](https://knightli.com/en/2026/01/19/jdcloud-ax6600-openwrt-swap-wan-lan1/)，附改前/改后 DTS）。

**亚瑟的 4 个千兆口都在同一颗 QCA8075 上、同属 ESS 标准路径，不属于该情况**——本方案全程不动 DTS。

## 5. 网口重分配操作（uci 层，setup-multiwan.sh 已自动化）

```sh
# 1) 把 lan1 从 br-lan 桥移出（<dev> 为 name='br-lan' 的 device 段名）
uci del_list network.<dev>.ports=lan1

# 2) 电信 DHCP 场景：lan1 直接作 wan2
uci set network.wan2=interface
uci set network.wan2.device=lan1
uci set network.wan2.proto=dhcp
# （PPPoE 场景则 proto=pppoe + username/password）

# 3) IPv6
#    联通 PPPoE 侧：wan6 跑在 pppoe-wan 上（DHCPv6-PD 取前缀）
uci set network.wan6=interface
uci set network.wan6.proto=dhcpv6
uci set network.wan6.device=pppoe-wan
uci set network.wan6.reqaddress=try
uci set network.wan6.reqprefix=auto
#    电信 DHCP 侧：在 lan1 上尽力而为（光猫不透传则 mwan3 自动降级）
uci set network.wan2_6=interface
uci set network.wan2_6.proto=dhcpv6
uci set network.wan2_6.device=lan1
uci set network.wan2_6.reqaddress=try
uci set network.wan2_6.reqprefix=auto

# 4) 防火墙：把 wan2 加入 wan 区域；LAN 侧 ip6assign=60 + odhcpd RA/DHCPv6
uci commit && /etc/init.d/network restart
```

## 6. 最终接线

```
联通光猫(桥接) ──────→ 亚瑟 wan 口    PPPoE + IPv6 (wan/wan6)
电信光猫(路由模式) ──→ 亚瑟 lan1 口   DHCP + IPv6尽力 (wan2/wan2_6)
亚瑟 lan2/lan3 ──→ 千兆交换机 ──→ 亚瑟B(AP) / 鲁班(AP) / NAS / 游戏PC
```

电信侧为双重 NAT（光猫 NAT + 网关 NAT）：建议在电信光猫后台给网关 wan2 的 MAC 绑定静态 IP 并设 DMZ，入站与 NAT 类型基本回到单层水平。

## 7. 验收清单

- [ ] `ifstatus wan2`：拿到电信光猫分配的 IP（DHCP）或拨号成功（PPPoE）
- [ ] 两台设备同时测速：两条线都跑流量（均衡生效）
- [ ] 下载机跑满时，游戏 ping 不跳（或按 mwan3 src_ip 规则分线）
- [ ] 拔掉一条线：另一条自动接管（failover）
- [ ] 整机断电重启 ×3：每次双线都能恢复，无路由抖动
- [ ] `mwan3 status`：各成员（wan/wan2/wan6/wan2_6）状态符合预期

## 参考资料

- [OpenWrt PR #19780 — qualcommax: ipq60xx: add JDCloud RE-SS-01 support](https://github.com/openwrt/openwrt/pull/19780)
- [ImmortalWrt 合入记录（含完整 DTS）](https://github.com/immortalwrt/immortalwrt/commit/16422510b52af3f14d126923968d34373ef6c7b7)
- [GL.iNet 论坛：GL-AX1800 dual WAN（同平台改口先例）](https://forum.gl-inet.com/t/gl-ax1800-dual-wan/52159)
- [雅典娜 2.5G 口 DTS 改法（需要改 DTS 的对照案例）](https://knightli.com/en/2026/01/19/jdcloud-ax6600-openwrt-swap-wan-lan1/)
- [OpenWrt mwan3 官方文档](https://openwrt.org/docs/guide-user/network/wan/multiwan/mwan3)