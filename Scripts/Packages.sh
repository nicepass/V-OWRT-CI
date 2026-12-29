#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 VIKINGYFY

#安装和更新软件包
UPDATE_PACKAGE() {
	local PKG_NAME=$1
	local PKG_REPO=$2
	local PKG_BRANCH=$3
	local PKG_SPECIAL=$4
	local PKG_LIST=("$PKG_NAME" $5)  # 第5个参数为自定义名称列表
	local REPO_NAME=${PKG_REPO#*/}

	echo " "

	# 删除本地可能存在的不同名称的软件包
	for NAME in "${PKG_LIST[@]}"; do
		# 查找匹配的目录
		echo "Search directory: $NAME"
		local FOUND_DIRS=$(find ../feeds/luci/ ../feeds/packages/ -maxdepth 3 -type d -iname "*$NAME*" 2>/dev/null)

		# 删除找到的目录
		if [ -n "$FOUND_DIRS" ]; then
			while read -r DIR; do
				rm -rf "$DIR"
				echo "Delete directory: $DIR"
			done <<< "$FOUND_DIRS"
		else
			echo "Not fonud directory: $NAME"
		fi
	done

	# 克隆 GitHub 仓库
	git clone --depth=1 --single-branch --branch $PKG_BRANCH "https://github.com/$PKG_REPO.git"

	# 处理克隆的仓库
	if [[ "$PKG_SPECIAL" == "pkg" ]]; then
		# 构造 find 的多个 -iname 条件，支持一个仓库里提取多个包目录。
		# 背景：上游 QiuSimons/luci-app-honk 改名 luci-app-daeuniverse 后，
		# 仓库里 honk/（核心）与 luci-app-daeuniverse/（界面）是两个包，
		# 原实现只按 -iname "*$PKG_NAME*" 匹配，只会提取 honk/，
		# 界面目录被整仓 rm -rf 一并删掉。
		# 现在把 PKG_LIST（第1参数 + 第5参数的自定义名称列表）全部纳入匹配。
		local FIND_ARGS=()
		for NAME in "${PKG_LIST[@]}"; do
			[ -z "$NAME" ] && continue
			[ ${#FIND_ARGS[@]} -gt 0 ] && FIND_ARGS+=("-o")
			FIND_ARGS+=("-iname" "*$NAME*")
		done
		# 用 mv 而非 cp：当外层目录名与内层包目录同名时（如
		# luci-app-qmodem-generic/luci-app-qmodem-generic/），cp -rf 会
		# 把内容复制进已存在的同名外层目录（自我嵌套），随后 rm -rf 外层
		# 会把刚复制的内容一并删除，导致包丢失。
		# 先把匹配项全部移到临时区，再清理仓库，最后统一归位，
		# 这样多个匹配目录（如 OpenClash 同时含 luci-app-openclash 和
		# openclash）都不会因中途 rm -rf 而丢失。
		PKG_MATCHES=$(find ./$REPO_NAME/*/ -maxdepth 3 -type d \( "${FIND_ARGS[@]}" \) 2>/dev/null)
		if [ -n "$PKG_MATCHES" ]; then
			mkdir -p "./_pkg_extract_$$"
			for PKG_DIR in $PKG_MATCHES; do
				mv "$PKG_DIR" "./_pkg_extract_$$/" 2>/dev/null
			done
			rm -rf "./$REPO_NAME"
			for PKG_TMP in "./_pkg_extract_$$"/*; do
				[ -e "$PKG_TMP" ] || continue
				mv "$PKG_TMP" "./$(basename "$PKG_TMP")"
				echo "Extracted package: $(basename "$PKG_TMP")"
			done
			rm -rf "./_pkg_extract_$$"
		else
			rm -rf "./$REPO_NAME"
		fi
	elif [[ "$PKG_SPECIAL" == "name" ]]; then
		mv -f $REPO_NAME $PKG_NAME
	fi
}

# 调用示例
# UPDATE_PACKAGE "OpenAppFilter" "destan19/OpenAppFilter" "master" "" "custom_name1 custom_name2"
# UPDATE_PACKAGE "open-app-filter" "destan19/OpenAppFilter" "master" "" "luci-app-appfilter oaf" 这样会把原有的open-app-filter，luci-app-appfilter，oaf相关组件删除，不会出现coremark错误。

# UPDATE_PACKAGE "包名" "项目地址" "项目分支" "pkg/name，可选，pkg为从大杂烩中单独提取包名插件；name为重命名为包名"
UPDATE_PACKAGE "argon" "sbwml/luci-theme-argon" "openwrt-25.12"
UPDATE_PACKAGE "aurora" "eamonxg/luci-theme-aurora" "master"
UPDATE_PACKAGE "aurora-config" "eamonxg/luci-app-aurora-config" "master"
UPDATE_PACKAGE "kucat" "sirpdboy/luci-theme-kucat" "master"
UPDATE_PACKAGE "kucat-config" "sirpdboy/luci-app-kucat-config" "master"
UPDATE_PACKAGE "noobwrt" "nooblk-98/luci-theme-noobwrt" "master"
UPDATE_PACKAGE "shadcn" "eamonxg/luci-theme-shadcn" "main"
UPDATE_PACKAGE "theme-fluent" "LazuliKao/luci-theme-fluent" "main"
UPDATE_PACKAGE "footstrap" "VizzleTF/luci-theme-footstrap" "main"
# vantage 新主题（上游 47ccfe2 引入）
# 仓库为多包结构（luci-theme-vantage + luci-app-vantage），必须用 pkg 模式分别提取；
# 默认模式只会克隆根目录，两个子包的 Makefile 都无法被扫描到。
UPDATE_PACKAGE "vantage" "anothaDev/luci-theme-vantage" "main" "pkg"

# MaoFan（猫点饭）主题：仓库 packages/ 下有 4 个包
#   luci-theme-maofan（主题）/ luci-app-maofan（家庭网络仪表盘）/
#   maofan-data（数据包，依赖 ucode* 与 rpcd）/ maofan-stun（60KB 纯 C 静态 STUN 工具）
# 同样是多包结构，但不能用上面 vantage 那种 pkg 模式：pkg 模式是
#     find $REPO_PATH/*/ -iname "*$PKG_NAME*" -prune -exec cp -rf {} ./package \;
#     rm -rf $REPO_PATH
# 本仓库里恰好有个与仓库同名的包 luci-theme-maofan，$REPO_PATH 正是
# ./package/luci-theme-maofan：cp 到 ./package/ 之后又被 rm -rf $REPO_PATH 删掉。
# bash 模拟该目录结构实测：
#     cp 后  luci-app-maofan luci-theme-maofan maofan-data maofan-stun
#     rm 后  luci-app-maofan maofan-data maofan-stun      ← 主题本体没了
# 所以自己 clone 到 ./tmp，再把这 4 个包逐个 cp 到 ./package/（平铺到一级目录，
# 与 pkg 模式期望的最终布局一致，OpenWrt 能扫到），最后删掉临时 clone。
MAOFAN_REPO_DIR=./tmp/maofan-theme-repo
rm -rf "$MAOFAN_REPO_DIR"
git clone --depth=1 --single-branch --branch main \
	https://github.com/huladabang/luci-theme-maofan.git "$MAOFAN_REPO_DIR"
mkdir -p ./package
for MAOFAN_PKG in "$MAOFAN_REPO_DIR"/packages/*/; do
	cp -rf "$MAOFAN_PKG" ./package/
done
rm -rf "$MAOFAN_REPO_DIR"
ls -d ./package/luci-theme-maofan ./package/luci-app-maofan ./package/maofan-data ./package/maofan-stun

UPDATE_PACKAGE "momo" "nikkinikki-org/OpenWrt-momo" "main"
UPDATE_PACKAGE "nikki" "nikkinikki-org/OpenWrt-nikki" "main"
UPDATE_PACKAGE "openclash" "vernesong/OpenClash" "dev" "pkg"
UPDATE_PACKAGE "passwall" "Openwrt-Passwall/openwrt-passwall" "main" "pkg"
UPDATE_PACKAGE "passwall2" "Openwrt-Passwall/openwrt-passwall2" "main" "pkg"

# asvow/luci-app-tailscale 仓库 2025-05-09 已归档，且无任何 Config 选用不带
# -community 的版本，属纯死链，2026-12-08 停用。
# 注意：下一行 community 版仍在用（GENERAL.txt 的 CONFIG_PACKAGE_luci-app-tailscale-community=y），
# 不可删除；它自带 feeds 覆盖版，故本行停用不影响 community 的获取。
#UPDATE_PACKAGE "luci-app-tailscale" "asvow/luci-app-tailscale" "main"
UPDATE_PACKAGE "luci-app-tailscale-community" "Tokisaki-Galaxy/luci-app-tailscale-community" "master"
UPDATE_PACKAGE "rtp2httpd" "stackia/rtp2httpd" "main"

#5G/CPE 模组与硬件监控（LianXia233 系列）
UPDATE_PACKAGE "airpi3000m-fancontrol" "LianXia233/luci-app-airpi3000m-fancontrol" "main"
UPDATE_PACKAGE "chfs" "LianXia233/luci-app-chfs" "main"
UPDATE_PACKAGE "fm350" "LianXia233/luci-app-fm350" "main"
UPDATE_PACKAGE "h5000m-netmode" "LianXia233/luci-app-h5000m-netmode" "main"
UPDATE_PACKAGE "mt5700" "LianXia233/luci-app-mt5700" "main"
UPDATE_PACKAGE "mt5700m" "LianXia233/luci-app-mt5700m" "main"
UPDATE_PACKAGE "netmonitor" "LianXia233/luci-app-netmonitor" "main"

#UPDATE_PACKAGE "athena-led" "unraveloop/JDC-AX6600-Athena-LED-Controller" "main"
UPDATE_PACKAGE "ddns-go" "sirpdboy/luci-app-ddns-go" "main"
UPDATE_PACKAGE "diskman" "sbwml/luci-app-diskman" "main"

UPDATE_PACKAGE "easytier" "EasyTier/luci-app-easytier" "main"
UPDATE_PACKAGE "mosdns" "sbwml/luci-app-mosdns" "v5" "" "v2dat"
UPDATE_PACKAGE "netspeedtest" "sirpdboy/netspeedtest" "main" "" "homebox ookla-speedtest"
UPDATE_PACKAGE "netwizard" "sirpdboy/luci-app-netwizard" "main"
UPDATE_PACKAGE "openlist2" "sbwml/luci-app-openlist2" "main"

UPDATE_PACKAGE "qbittorrent" "sbwml/luci-app-qbittorrent" "master" "" "qt6base qt6tools rblibtorrent"
# qmodem 改用 feeds 机制安装（见 WRT-CORE.yml 的 Update Feeds 步骤）
# 该仓库为多包 feed 结构（application/ driver/ luci/），
# git clone 到 package/QModem/ 会使所有包无法被扫描到
# UPDATE_PACKAGE "qmodem" "FUjr/QModem" "main"
UPDATE_PACKAGE "quickfile" "sbwml/luci-app-quickfile" "main"
UPDATE_PACKAGE "timecontrol" "sirpdboy/luci-app-timecontrol" "main"
# honk: 基于 eBPF 的透明代理引擎（dae 兼容）+ LuCI 界面。
# 仓库为多包结构（honk/ 核心服务 + luci-app-honk/ 界面），用 pkg 模式分别提取。
# 注意：honk-core 仅提供 x86_64 / aarch64 预编译 musl 二进制；
# 且包 DEPENDS 含 @KERNEL_XDP_SOCKETS 与 CO-RE BTF 需求，内核未启用则包不可见。
#
# 跟随 master。上游从 2026.11.03 起改成 build_honk_core.sh 用 zig 现场编译
# Rust + eBPF，runner 没有 zig/rustup，直接编是必挂的 —— 但【不要 pin 旧 tag】：
# 曾固定到 honk_415.3_pre1-r1，几小时后上游就把该 tag 和 release 一并删除，
# 导致 clone 报 `Remote branch honk_415.3_pre1-r1 not found in upstream origin`。
# 现在的做法是在 Handles.sh 里预置官方 release 的预编译 honk-core 二进制，
# 让 build_honk_core.sh 的 --if-needed 直接跳过编译。详见 Handles.sh 的 2c 段。
# 上游 2026-11-28 起仓库由 QiuSimons/luci-app-honk 改名 QiuSimons/luci-app-daeuniverse，
# 包结构变为 honk/（核心）+ dae/（dae 核心）+ luci-app-daeuniverse/（统一界面）。
# 界面包 LUCI_DEPENDS 含 +DAEU_WITH_HONK:honk +DAEU_WITH_DAE:dae，两者 default 均 y，
# 即选中界面会同时拉入 honk 与 dae —— 只要 honk 的目标需在 Config 显式写 DAEU_WITH_DAE=n。
# 第 5 参数必须带 luci-app-daeuniverse，否则 pkg 模式只按 "honk" 匹配、界面目录会被删掉。
UPDATE_PACKAGE "honk" "QiuSimons/luci-app-daeuniverse" "master" "pkg" "luci-app-daeuniverse"
# viking 包组：上游 64b8aea 新增 miniupnpd 与 luci-app-upnp
# （此前 upnp 编译报错的问题上游已修复，故一并取入）
UPDATE_PACKAGE "viking" "VIKINGYFY/packages" "main" "" "axonhub diskmanager gecoosac miniupnpd sing-box luci-app-homeproxy luci-app-upnp luci-app-wolultra"

#更新软件包版本
UPDATE_VERSION() {
	local PKG_NAME=$1
	local PKG_MARK=${2:-false}
	local PKG_FILES=$(find ./ ../feeds/packages/ -maxdepth 3 -type f -wholename "*/$PKG_NAME/Makefile")

	if [ -z "$PKG_FILES" ]; then
		echo "$PKG_NAME not found!"
		return
	fi

	echo -e "\n$PKG_NAME version update has started!"

	for PKG_FILE in $PKG_FILES; do
		local PKG_REPO=$(grep -Po "PKG_SOURCE_URL:=https://.*github.com/\K[^/]+/[^/]+(?=.*)" $PKG_FILE)
		local PKG_TAG=$(curl -sL "https://api.github.com/repos/$PKG_REPO/releases" | jq -r "map(select(.prerelease == $PKG_MARK)) | first | .tag_name")

		local OLD_VER=$(grep -Po "PKG_VERSION:=\K.*" "$PKG_FILE")
		local OLD_URL=$(grep -Po "PKG_SOURCE_URL:=\K.*" "$PKG_FILE")
		local OLD_FILE=$(grep -Po "PKG_SOURCE:=\K.*" "$PKG_FILE")
		local OLD_HASH=$(grep -Po "PKG_HASH:=\K.*" "$PKG_FILE")

		local PKG_URL=$([[ "$OLD_URL" == *"releases"* ]] && echo "${OLD_URL%/}/$OLD_FILE" || echo "${OLD_URL%/}")

		local NEW_VER=$(echo $PKG_TAG | sed -E 's/[^0-9]+/\./g; s/^\.|\.$//g')
		local NEW_URL=$(echo $PKG_URL | sed "s/\$(PKG_VERSION)/$NEW_VER/g; s/\$(PKG_NAME)/$PKG_NAME/g")
		local NEW_HASH=$(curl -sL "$NEW_URL" | sha256sum | cut -d ' ' -f 1)

		echo "old version: $OLD_VER $OLD_HASH"
		echo "new version: $NEW_VER $NEW_HASH"

		if [[ "$NEW_VER" =~ ^[0-9].* ]] && dpkg --compare-versions "$OLD_VER" lt "$NEW_VER"; then
			sed -i "s/PKG_VERSION:=.*/PKG_VERSION:=$NEW_VER/g" "$PKG_FILE"
			sed -i "s/PKG_HASH:=.*/PKG_HASH:=$NEW_HASH/g" "$PKG_FILE"
			echo "$PKG_FILE version has been updated!"
		else
			echo "$PKG_FILE version is already the latest!"
		fi
	done
}

#UPDATE_VERSION "软件包名" "测试版，true，可选，默认为否"
# sing-box 与 tailscale 均不再由本脚本更新版本，改由上游 VIKINGYFY/packages
# 的 Makefile 决定（与 main 分支保持一致）。
#
# 取消 sing-box 版本更新的原因：
#   1. 上游 luci-app-homeproxy 自 20261008 起硬依赖 sing-box >= 1.15.0_alpha10，
#      homeproxy 的重构依赖 1.15 的新特性（multi_queue / 新 TUN 协议栈 /
#      auto_redirect 新 mark 体系）。改成正式版 1.14.x 会导致依赖不满足、
#      homeproxy 被 kconfig 隐藏；上游作者亦明确表示不会为旧版本做兼容
#      （见 VIKINGYFY/OpenWrt-CI#416）。
#   2. 本函数对该包本来就无效：上游 PKG_VERSION 形如 1.15.0_alpha12，
#      '_' 不是合法 dpkg 版本字符，dpkg --compare-versions 报
#      "bad syntax" 并返回非 0，判定结果永远是 "already the latest"，
#      sed 从不执行。且函数只改 PKG_VERSION/PKG_HASH，不改决定下载地址的
#      PKG_UPSTREAM_VERSION，即使生效也会造成版本号与源码错配。
#   3. 由上游决定版本即可保证 homeproxy 与 sing-box 始终配套。
#UPDATE_VERSION "sing-box"
#UPDATE_VERSION "tailscale"

#引入私有扩展脚本
if [ -f "$GITHUB_WORKSPACE/Scripts/PRIVATE.sh" ]; then
	source "$GITHUB_WORKSPACE/Scripts/PRIVATE.sh"
fi
