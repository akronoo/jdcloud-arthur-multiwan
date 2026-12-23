# 亚瑟（RE-SS-01）多 WAN 固件 v3 —— 构建说明与使用指南

> **本仓库**：京东云无线宝亚瑟（RE-SS-01）OpenWrt 多 WAN 固件完整方案——DTS/网口分析、可复现构建、双 WAN + IPv6 一键配置、已编译固件。DTS 结论先行：**原生双 WAN 无需改 DTS**，纯配置即可（同平台有官方先例），详见 [docs/dts-analysis.md](docs/dts-analysis.md)。

## 仓库结构

| 路径 | 说明 |
|---|---|
| `README.md` | 本指南：构建 / 刷机 / 双WAN+IPv6 配置 / 验收 / NSS 固件选型 |
| `docs/dts-analysis.md` | DTS 分析：ESS 硬件结构、网口划分、原生双 WAN 为何无需改 DTS、重分配方法与验收 |
| `build.sh` | 一键构建脚本（OpenWrt snapshot ImageBuilder，任意 x86_64 Linux 可复现） |
| `setup-multiwan.sh` | 路由器端一键配置脚本 v3（双 WAN + IPv6 + mwan3 + flow offloading，兼容社区 NSS 固件） |
| `firmware/` | 已编译 sysupgrade 固件 + SHA256 + 包清单（208 包） |

> v3 变更：**电信线改为 DHCP 接入**（光猫保持路由模式，无需改桥接）；新增 **flow offloading 转发加速**；脚本自动适配 **社区 NSS 固件**（自动补装 mwan3）；新增 **§10 NSS 固件选型**。
> 线路模型：**联通 = PPPoE**（光猫已桥接，网关拨号）；**电信 = DHCP**（光猫路由模式拨号，网关从光猫取地址，双重 NAT，用 DMZ 优化）。

## 1. 这个固件是什么（官方版）

| 项目 | 内容 |
|---|---|
| 设备 | 京东云无线宝 亚瑟 AX1800 Pro（JDCloud RE-SS-01，IPQ6000/IPQ6018，512MB RAM，eMMC） |
| 固件 | OpenWrt **snapshot**（2026-12-21 构建，内核 6.18.68，apk 包体系，共 208 个包） |
| 构建方式 | OpenWrt 官方 ImageBuilder（qualcommax/ipq60xx target）+ 自定义 PACKAGES |
| 设备支持 | OpenWrt 官方设备支持（[PR #19780](https://github.com/openwrt/openwrt/pull/19780)） |
| 多线 | **mwan3 2.12.5**（v4+v6 负载均衡/故障切换）+ curl + ip-tiny/iptables-nft/ipset |
| Web 界面 | **LuCI 全集** + **简体中文** + luci-proto-ipv6/ppp + 软件包管理器 |
| 监控 | **nlbwmon**（按设备带宽统计/排行）、**collectd/statistics**（线路/CPU/内存/无线曲线） |
| 加速 | 软件 flow offloading（脚本自动开启）；**不含 NSS**（官方源码无 NSS 驱动，社区 NSS 版见 §10） |
| 无线 | ath11k + QCN5022/QCN5052 固件 + 本机校准包（ipq-wifi-jdcloud_re-ss-01） |
| 文件 | `openwrt-qualcommax-ipq60xx-jdcloud_re-ss-01-squashfs-sysupgrade.bin`（14,653,715 字节） |
| SHA256 | `a75691705617b11af32c251de547eafc822ed12f3ab6ed47db7306dfd8565074`（见 sha256sums.txt） |

> 与官方 snapshot 二进制同源同内核，只是预装了上述软件包。RE-SS-01 尚未进入任何稳定版，官方支持只存在于 snapshot；kmods 锁定内核哈希（6.18.68-1-2e84e0ef…），无错配。完整包清单见 `image-manifest.txt`。

## 2. 刷机（JDCOS → OpenWrt）

⚠️ **刷机前必须备份**：全部 mtd 分区 + eMMC 前部区域，**尤其是 `0:ART`（WiFi 校准数据，每台唯一，丢了 WiFi 就没了）**。

刷机入口两条路（教程内含 U-Boot 文件校验值与救砖方法）：

1. **免拆路线**（仅旧固件可用；JDCOS r4546 起官方已封堵 telnet 解锁）：
   浏览器 Console 注入开 telnet → 刷第三方 U-Boot → U-Boot Web Recovery 上传本 sysupgrade.bin。
   - 图文教程（拆机+免拆+恢复原厂，含工具包）：https://www.getpicion.com/archives/4840
2. **拆机 9008 路线**（任何固件版本都可用，最稳）：
   撬开上盖 → 9008（EDL/Sahara）短接 → QSahara 上传引导进 U-Boot → 刷机。
   - 恩山教程：https://www.right.com.cn/forum/thread-8424961-137-1.html （刷 U-Boot+备份）
   - 恩山 9008 帖：https://www.right.com.cn/forum/thread-8450827-1-1.html

**回滚**：保留的备份可随时刷回原厂 JDCOS（U-Boot 页面或 9008）。

## 3. 首次启动

1. 上电后电脑接 lan2/lan3 口，访问 `http://192.168.1.1` 进入 **LuCI**（首次无密码，先设 root 密码）。SSH 同样可用。
2. 建议顺序：先跑 §4 的一键脚本（会改 LAN IP），之后一律用新 IP 访问。
3. Wi-Fi：LuCI → 网络 → 无线 → 启用/扫描 → 设 SSID/密码（脚本已预生成无线设备段）。**建议亚瑟只做网关，Wi-Fi 交给下挂的亚瑟B/鲁班（AP 模式）**。

## 4. 双 WAN + IPv6 一键配置（v3 脚本）

### 接线与线路模型
```
联通光猫(桥接, 已改) ──→ 亚瑟 wan 口    PPPoE 拨号 + IPv6 (wan/wan6)
电信光猫(路由模式, 保持不动) ──→ 亚瑟 lan1 口   DHCP 取地址 + IPv6 尽力而为 (wan2/wan2_6)
亚瑟 lan2/lan3 ──→ 千兆交换机 ──→ 亚瑟B(AP) / 鲁班(AP) / NAS / 游戏PC
```
- **电信光猫不用改桥接**（它继续用光猫里的账号拨号），网关 wan2 从光猫 DHCP 取地址。
- 代价：电信线是**双重 NAT**（光猫 NAT + 网关 NAT）。优化：在电信光猫后台**给网关 wan2 的 MAC 绑定静态 IP，再对该 IP 开 DMZ**——入站和 NAT 类型基本等同单层 NAT。
- 网段冲突检查：电信光猫 LAN 网段（常见 192.168.1.1）不能与网关 LAN（脚本默认 192.168.10.1/24）相同；冲突就改光猫或改脚本里的 LAN_IP。

### 运行脚本
```sh
# 1. 编辑 setup-multiwan.sh 开头变量: LAN_IP、联通 PPPoE 账号密码 (电信 DHCP 无需账密)
# 2. 上传并执行:
scp setup-multiwan.sh root@192.168.1.1:/tmp/
ssh root@192.168.1.1 "sh /tmp/setup-multiwan.sh"
# 3. SSH 会断开(LAN IP 已改), 重连: ssh root@<新IP> 或浏览器 http://<新IP>
```

脚本做全部事情：备份 /etc/config → LAN 改 IP/ip6assign → **wan=联通 PPPoE** → **lan1 移出桥改为 wan2=电信 DHCP** → **wan6（pppoe-wan 上 DHCPv6-PD）+ wan2_6（lan1 上尽力而为）** → LAN 开 RA/DHCPv6 → wan2 入防火墙 wan 区域 + **开启 flow offloading** → 检测/自动安装 mwan3（apk 或 opkg，兼容 NSS 固件）→ 写入 mwan3 v4+v6 配置 → 启用 uhttpd/mwan3 → 重启网络。

### 关于"lan1 改 wan2"的平台说明
同平台先例：GL.iNet 官方论坛对同款 ipq60xx/ESS 平台的 GL-AX1800 给出过相同的"LAN 口改第二 WAN"做法：https://forum.gl-inet.com/t/gl-ax1800-dual-wan/52159 。**刷完务必按 §7 实测**；若 wan2 拨号/取址异常（理论小概率），保底方案：管理型交换机把两条线各打一个 VLAN trunk 进 wan 口，建 `wan.10`/`wan.20` 子接口（总和 ≤1Gbps）。

## 5. IPv6 说明

- **联通侧（wan6）**：PPPoE 拨号成功后 netifd 创建 `pppoe-wan`，wan6 在其上跑 DHCPv6-PD 请求前缀（命名规则来自固件内 `ppp.sh` 的 `${proto}-${config}`）。LAN 由 odhcpd 用 wan6 委派的前缀发 RA/DHCPv6（`ip6assign 60` 切 /64）。
- **电信侧（wan2_6）**：光猫路由模式下，v6 能否下发到网关取决于光猫行为——拿不到地址时 mwan3 自动把 wan2_6 判 offline，**v6 退回联通单线，不影响 v4 均衡**（优雅降级）。想要电信线 v6 完全可控，以后可把光猫改桥接再拨号（可选，非必须）。
- **出站**：mwan3 v6 成员参与均衡；v6 无 NAT，客户端源地址不变，非对称回程由路由保证，属正常。
- **入站**：防火墙 wan 区域默认拒绝入站 v6；需要外部访问 NAS/摄像头时在 LuCI → 防火墙 → 端口转发里建 v6 规则。远程访问建议 DDNS：`apk add ddns-scripts luci-app-ddns`。
- **排查**：`ifstatus wan6`/`ifstatus wan2_6` 看前缀；`ip -6 addr` 看地址；`ip link | grep pppoe` 核对网口名。若 LAN 拿不到 v6 而 wan6 有前缀：多半运营商只委派 /64，把 `network.lan.ip6assign` 从 60 改 64。

## 6. mwan3、转发加速与带宽监控

**mwan3**（脚本已写好 `/etc/config/mwan3`，语法对应 2.12.5）：
- 默认 `balanced`：v4+v6 双线按权重均衡新连接；HTTPS(443) 规则带 `sticky`（同源 IP 固定走同一条线）。
- 探测目标：v4 用 223.5.5.5/119.29.29.29，v6 用 2400:3200:baba::1/2402:4e00::。
- 内置策略：`failover`（联通主/电信备，含 v6）、`wan_only`、`wan2_only`；整体切换：`uci set mwan3.default_rule_v4.use_policy='failover' && uci commit mwan3 && /etc/init.d/mwan3 restart`。
- 按设备分线：配置里附注释示例（src_ip 规则），改 IP 去注释即可。

**转发加速**：脚本已开 `flow_offloading`（软件快转，NAT 吞吐显著提升；kmod-nft-offload 已在固件里）。**与 SQM/QoS 互斥**——要开 SQM 就得关掉它。NSS 固件上两者可共存（NSS 处理得了的走 NSS，其余走快转）。

**带宽监控**：
- **nlbwmon**（LuCI 找"带宽监控"）：按设备统计上/下行、实时排行、历史曲线——看"谁在吃带宽"。
- **statistics**（LuCI 找"统计"）：先在 Collectors 启用采集项（接口流量/CPU/内存/无线），Graphs 里出曲线——看"线路利用率趋势"。
- NSS 社区固件若未带这两项：`apk add nlbwmon luci-app-nlbwmon luci-app-statistics`（官方版已内置）。

## 7. 验收清单

- [ ] `mwan3 status`：wan/wan2（及 wan6/wan2_6，若可用）逐渐 online
- [ ] `ifstatus wan`：联通 PPPoE 拿到公网/大内网 IP；`ifstatus wan2`：电信 DHCP 拿到**光猫分配的内网 IP**（正常现象，双重 NAT 所致）
- [ ] 电信光猫已给 wan2 绑定静态 IP + DMZ（强烈建议，否则电信线入站/NAT 类型受限）
- [ ] `ifstatus wan6`：联通 IPv6 前缀委派成功；客户端拿到 v6 后测 https://test-ipv6.com
- [ ] 整机断电重启 ×3：两条线每次都能上来，无路由抖动（`logread -e mwan3`）
- [ ] 开机过程中拔掉其中一条线：另一条能接管（failover）
- [ ] 两台设备同时测速：两条线都跑流量；下载机测速时游戏 ping 不跳
- [ ] 高吞吐测速时观察 CPU：官方版 flow offload 下 CPU 应明显下降；NSS 固件应更低（见 §10 验证法）
- [ ] LuCI 里 nlbwmon 有各设备流量；statistics 出曲线
- [ ] `nslookup baidu.com <新LANIP>`：DNS 正常；外网（手机流量）测试所需入站服务

## 8. 已知限制

1. **snapshot 固件**：RE-SS-01 无稳定版可用；后续可 `sysupgrade` 同设备新 snapshot 或用 LuCI 包管理器。
2. **官方版无 NSS**：NSS 驱动不在官方源码内，只能用 §10 的社区构建；官方版用 flow offloading 兜底（千兆内够用）。
3. **电信线双重 NAT**：光猫路由模式所致；DMZ 可大幅缓解，彻底解决需光猫改桥接（可选）。
4. **回血功能消失**：刷 OpenWrt 后京东云无线宝积分/回血停止（可用备份刷回恢复）。
5. **无线规格低**（AX1800 2×2）：定位网关，不定位无线覆盖。
6. **IPv6 依赖运营商/光猫**：已做优雅降级；入站 v6 默认拒绝，需自建规则。
7. 9008 刷机需拆机；免拆路线依赖旧固件版本。

## 9. 自行复现构建（官方版，任意 x86_64 Linux）

```bash
wget https://downloads.openwrt.org/snapshots/targets/qualcommax/ipq60xx/openwrt-imagebuilder-qualcommax-ipq60xx.Linux-x86_64.tar.zst
tar --zstd -xf openwrt-imagebuilder-qualcommax-ipq60xx.Linux-x86_64.tar.zst
cd openwrt-imagebuilder-qualcommax-ipq60xx.Linux-x86_64
touch staging_dir/host/.prereq-build   # (若构建机没有 GNU awk) 跳过前置检查
make image PROFILE=jdcloud_re-ss-01 \
  PACKAGES="mwan3 curl luci luci-i18n-base-zh-cn nlbwmon luci-app-nlbwmon luci-app-statistics"
# 产物: bin/targets/qualcommax/ipq60xx/openwrt-qualcommax-ipq60xx-jdcloud_re-ss-01-squashfs-sysupgrade.bin
```
> 注意：官方 ImageBuilder **无法集成 NSS**（NSS 是社区内核补丁+固件 blob，不在官方源码树），NSS 只能走 §10 的社区构建/CI。

## 10. GitHub Actions 自动构建（CI）

CI 拆分为两个工作流，构建逻辑收敛在共享 action `.github/actions/build-arthur`（配方与 §9 一致，改一处两边生效）：

| 工作流 | 触发 | 结果 |
|---|---|---|
| `build-firmware.yml` | push 到 `main` / 每周一 11:30（北京时间）定时 / 手动 Run workflow | 构建 → **Artifacts**（保留 30 天） |
| `release-firmware.yml` | 推送 `v*` 标签（`git tag v1.1.0 && git push origin v1.1.0`） | 构建 → **GitHub Release**（长期保存，正式版本用） |

**并发控制（有新推送即结束旧的）**：

- 构建通道：`main` 有新推送 → 立即终止进行中的旧构建（`concurrency: build-<分支>` + `cancel-in-progress: true`）
- 发布通道：打新 tag → 立即终止进行中的旧发布构建（`concurrency: release`）
- 两通道相互独立：push main 不会误杀进行中的 Release 构建，反之亦然

手动触发支持"追加软件包"输入（空格分隔）。每次构建产物：`…sysupgrade.bin`（固件本体）、`image-manifest.txt`（包清单）、`sha256sums.txt`（校验值）、`version.txt`（构建时间/内核版本/提交号/触发方式）。

说明：runner 的 awk 是 mawk，action 已自动跳过 ImageBuilder 的 GNU awk 前置检查；ImageBuilder 每次从官方 snapshot 源现取，kmods 自动锁定当次内核哈希；actions 均为 node24 运行时（v7），无 Node.js 20 弃用警告。

## 11. NSS 硬件加速固件（社区构建，可选）

NSS = 高通 NPU 网络加速（硬件 NAT/转发，高吞吐下 CPU 占用大幅降低）。三个**开源**的亚瑟（RE-SS-01）NSS 构建，任选其一：

| 固件 | 基座/内核 | 已核实的要点 | 地址 |
|---|---|---|---|
| **JDCloud-Portable**（包最全，推荐先试） | ImmortalWrt + NSS，内核 6.18.52，apk | 331 包：LuCI+中文、curl、watchcat、ttyd、tailscale、cpufreq、travelmate；**NSS 全栈**（kmod-qca-nss-drv/dp/crypto + nss-firmware-ipq60xx）；无 mwan3（本包脚本自动补装）；2026-09-20 | [uiYzzi/openwrt-ci-roc Releases](https://github.com/uiYzzi/openwrt-ci-roc/releases)（tag: JDCloud-Portable） |
| **ImmortalWrt-NSS v0.2.0**（最新） | ImmortalWrt + NSS | 2026-12-18 发布；re-ss-01 sysupgrade SHA256：`24d52bc020666dd4b21f11dde671c93f5210d6b8dc159b36b9c1649744d76a14`；包清单未公开 | [shookgao/jdcloud-openwrt-firmware Releases](https://github.com/shookgao/jdcloud-openwrt-firmware/releases)（tag: auto-20261218-87b57bf） |
| **JDC-Arthur**（可自编译最新版） | LiBwrt 25.12-nss，内核 6.12 | 基础版 / sing-box TProxy 双栈版；fork 后在 GitHub Actions 手动运行工作流即可云编译最新固件 | [eze-root/JDC-Arthur](https://github.com/eze-root/JDC-Arthur) |

**使用注意**：
1. 刷机路径与本包官方版相同（U-Boot/9008，见 §2）；从官方版 sysupgrade 到社区版若因基座不同被拒，用 `sysupgrade -F` 或走 U-Boot recovery/initramfs 全新刷入。
2. **刷完社区 NSS 固件后，重跑本包 `setup-multiwan.sh` 即可**——脚本是 OpenWrt 通用的（uci/netifd），检测不到 mwan3 会自动 `apk add`/`opkg install` 补装，其余配置（双 WAN/IPv6/防火墙）完全一致。
3. 社区固件为第三方编译：下载后核对 SHA256（shookgao 的校验值见上表），源码公开可审计；稳定性责任自负，建议保留官方版作为回退。
4. 国内直连 GitHub Releases 可能缓慢，可自备镜像加速。
5. **NSS 是否生效的验证**：双线高吞吐测速（如 iperf3/speedtest 跑满）时对比 CPU 占用——NSS 卸载后 CPU 应显著低于官方版 flow offload 水平；部分固件在 LuCI 状态页或 `logread` 里有 nss/ecm 相关条目。

---
构建环境：OpenWrt 官方 snapshot ImageBuilder（2026-12-21），v3 更新于 2026-12-22。
完整包清单见 `image-manifest.txt`（208 包）。