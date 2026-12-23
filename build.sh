#!/usr/bin/env bash
# =============================================================================
# 亚瑟 (JDCloud RE-SS-01) 多WAN 官方固件一键构建脚本
# 基座: OpenWrt snapshot ImageBuilder (qualcommax/ipq60xx target)
# 产物: 内置 mwan3 + curl + LuCI中文 + nlbwmon带宽监控 + statistics统计 的 sysupgrade 镜像
#
# 用法: 在任意 x86_64 Linux 上执行  ./build.sh
# 可选环境变量:
#   IB_URL    指定某日的 ImageBuilder 下载地址 (默认取官方 snapshot 当前版)
#   PROFILE   设备 profile (默认 jdcloud_re-ss-01)
#   PACKAGES  追加包列表 (默认见下)
# 说明:
#   - 无需 GNU awk: 脚本自动 touch prereq stamp 跳过前置检查 (mawk 环境可用)
#   - kmods 由 ImageBuilder 锁定到内核哈希, 无版本漂移问题
#   - 完整手动步骤见 README.md §9
# =============================================================================
set -euo pipefail

PROFILE="${PROFILE:-jdcloud_re-ss-01}"
PACKAGES="${PACKAGES:-mwan3 curl luci luci-i18n-base-zh-cn nlbwmon luci-app-nlbwmon luci-app-statistics}"
IB_URL="${IB_URL:-https://downloads.openwrt.org/snapshots/targets/qualcommax/ipq60xx/openwrt-imagebuilder-qualcommax-ipq60xx.Linux-x86_64.tar.zst}"

WORKDIR="$(cd "$(dirname "$0")" && pwd)/build-work"
mkdir -p "$WORKDIR"
cd "$WORKDIR"

if ! ls -d openwrt-imagebuilder-* >/dev/null 2>&1; then
  echo ">> 下载 ImageBuilder: $IB_URL"
  curl -fL --retry 3 -o ib.tar.zst "$IB_URL"
  echo ">> 解压..."
  tar --zstd -xf ib.tar.zst
else
  echo ">> 复用已解压的 ImageBuilder"
fi

IB_DIR="$(ls -d openwrt-imagebuilder-* | head -1)"
cd "$IB_DIR"

# 构建机只有 mawk(无 GNU awk)时跳过前置检查
if [ ! -f staging_dir/host/.prereq-build ]; then
  echo ">> 跳过 GNU awk 前置检查 (touch stamp)"
  touch staging_dir/host/.prereq-build
fi

echo ">> 开始构建: PROFILE=$PROFILE"
echo ">> PACKAGES=$PACKAGES"
FORCE=1 make image PROFILE="$PROFILE" PACKAGES="$PACKAGES"

echo ""
echo ">> 构建完成, 产物:"
ls -lh bin/targets/qualcommax/ipq60xx/*.bin bin/targets/qualcommax/ipq60xx/*.manifest 2>/dev/null || true
echo ""
echo ">> SHA256:"
sha256sum bin/targets/qualcommax/ipq60xx/*.bin 2>/dev/null || true
echo ""
echo ">> 刷机路径与配置方法见仓库 README.md"