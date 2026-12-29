#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 VIKINGYFY & nicepass

# =================================================================
# 1. 源码路径自动识别与定位（兼容本地、Actions 及多架构目录结构）
# =================================================================
WRT_DIR=""
if [ -n "$GITHUB_WORKSPACE" ] && [ -d "$GITHUB_WORKSPACE/wrt/package" ]; then
	WRT_DIR="$GITHUB_WORKSPACE/wrt"
elif [ -d "/mnt/build_wrt/package" ]; then
	WRT_DIR="/mnt/build_wrt"
elif [ -d "package" ]; then
	WRT_DIR="$(pwd)"
elif [ -d "openwrt/package" ]; then
	WRT_DIR="$(pwd)/openwrt"
elif [ -d "../package" ]; then
	WRT_DIR="$(cd .. && pwd)"
fi

if [ -n "$WRT_DIR" ]; then
	echo "========================================="
	echo "Located OpenWrt Source Root at: $WRT_DIR"
	echo "========================================="
	cd "$WRT_DIR" || exit 1
else
	echo "Warning: Could not locate OpenWrt source root directory!"
fi

PKG_PATH="$WRT_DIR/package"
FEEDS_DIR="$WRT_DIR/feeds"
FILES_DIR="$WRT_DIR/files"
TARGET_DIR="$WRT_DIR/target"

# =================================================================
# 2. 预置 HomeProxy 规则与 Dashboard 数据
# =================================================================
hp_preset_resources() (
	local HP_DIR="$1"
	RESOURCES_DIR="$HP_DIR/root/etc/homeproxy/resources"
	DASHBOARD_DIR="$HP_DIR/root/etc/homeproxy/dashboard"

	GEOIP_SOURCE="${GEOIP_SOURCE:-https://cdn.jsdelivr.net/gh/SagerNet/sing-geoip@rule-set/geoip-cn.srs}"
	GEOIP_VERSION_URL="${GEOIP_VERSION_URL:-https://github.com/SagerNet/sing-geoip/releases/latest}"
	GEOSITE_SOURCE="${GEOSITE_SOURCE:-https://cdn.jsdelivr.net/gh/SagerNet/sing-geosite@rule-set-unstable/geosite-cn.srs}"
	GEOSITE_VERSION_URL="${GEOSITE_VERSION_URL:-https://github.com/SagerNet/sing-geosite/releases/latest}"
	DASHBOARD_SOURCE="${DASHBOARD_SOURCE:-https://codeload.github.com/SagerNet/sing-box-dashboard/zip/refs/heads/gh-pages}"
	DASHBOARD_VERSION_URL="${DASHBOARD_VERSION_URL:-https://github.com/SagerNet/sing-box-dashboard/commits/gh-pages.atom}"
	USER_AGENT="${USER_AGENT:-HomeProxy resource preset}"

	TMP_DIR="$(mktemp -d)" || {
		echo "Failed to prepare temporary resource directory." >&2
		return 1
	}
	DASHBOARD_STAGE="${DASHBOARD_DIR}.new.$$"
	trap 'rm -rf -- "$TMP_DIR" "$DASHBOARD_STAGE" "$RESOURCES_DIR/.update.$$.tmp"' EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM

	warn() {
		echo "WARNING: $*" >&2
	}

	fetch_release_version() {
		local effective_url version
		effective_url="$(curl -fsSL --compressed --retry 3 --retry-all-errors \
			--retry-delay 1 --connect-timeout 10 --max-time 30 \
			-A "$USER_AGENT" -o /dev/null -w '%{url_effective}' "$1")" || return 1
		version="${effective_url##*/}"
		case "$version" in
			''|*[!0-9]*) return 1 ;;
		esac
		printf '%s\n' "$version"
	}

	fetch_dashboard_version() {
		local feed version
		feed="$(curl -fsSL --compressed --retry 3 --retry-all-errors \
			--retry-delay 1 --connect-timeout 10 --max-time 30 \
			-A "$USER_AGENT" "$DASHBOARD_VERSION_URL")" || return 1
		version="$(printf '%s\n' "$feed" | awk -F '[<>]' '
			/<updated>/ {
				version = $3
				gsub(/[-:TZ]/, "", version)
				print version
				exit
			}
		')"
		case "$version" in
			??????????????) case "$version" in *[!0-9]*) return 1 ;; esac ;;
			*) return 1 ;;
		esac
		printf '%s\n' "$version"
	}

	download() {
		curl -fsSL --compressed --retry 3 --retry-all-errors --retry-delay 1 \
			--connect-timeout 10 --max-time 60 -A "$USER_AGENT" -o "$2" "$1" &&
			test -s "$2"
	}

	validate_rule_set() {
		# Download checks cover transfer errors; only check the SRS envelope here.
		[[ "$(head -c 3 "$1" 2>/dev/null)" == SRS && $(wc -c < "$1") -gt 4 ]]
	}

	versioned_url() {
		case "$1" in
		http://*|https://*) printf '%s?v=%s' "$1" "$2" ;;
		*) printf '%s' "$1" ;;
		esac
	}

	install_rule_set() {
		local source_file="$1" version="$2" resource="$3"
		local stage_dir="$RESOURCES_DIR/.update.$$.tmp"

		mkdir -p "$stage_dir" &&
			cp "$source_file" "$stage_dir/$resource.srs" &&
			printf '%s\n' "$version" > "$stage_dir/$resource.ver" &&
			chmod 0644 "$stage_dir/$resource.srs" "$stage_dir/$resource.ver" &&
			mv -f "$stage_dir/$resource.srs" "$RESOURCES_DIR/$resource.srs" &&
			mv -f "$stage_dir/$resource.ver" "$RESOURCES_DIR/$resource.ver"
	}

	update_rule_set() {
		local resource="$1" source_url="$2" version_url="$3"
		local version old_version

		version="$(fetch_release_version "$version_url")" || return 1
		old_version="$(cat "$RESOURCES_DIR/$resource.ver" 2>/dev/null)"
		if [ "$old_version" = "$version" ] && validate_rule_set "$RESOURCES_DIR/$resource.srs"; then
			echo "HomeProxy resources: $resource $version (current)"
			return 0
		fi
		download "$(versioned_url "$source_url" "$version")" "$TMP_DIR/$resource.srs" &&
			validate_rule_set "$TMP_DIR/$resource.srs" &&
			install_rule_set "$TMP_DIR/$resource.srs" "$version" "$resource" || return 1
		echo "HomeProxy resources: $resource $version"
	}

	update_dashboard() {
		local version old_version index source_dir=""
		local backup_dir="${DASHBOARD_DIR}.old.$$"

		version="$(fetch_dashboard_version)" || return 1
		old_version="$(cat "$DASHBOARD_DIR/dashboard.ver" 2>/dev/null)"
		if [ "$old_version" = "$version" ] && [ -s "$DASHBOARD_DIR/index.html" ]; then
			echo "HomeProxy dashboard: $version (current)"
			return 0
		fi
		download "$(versioned_url "$DASHBOARD_SOURCE" "$version")" "$TMP_DIR/dashboard.zip" &&
			unzip -q "$TMP_DIR/dashboard.zip" -d "$TMP_DIR/dashboard" || return 1
		for index in "$TMP_DIR/dashboard/index.html" "$TMP_DIR"/dashboard/*/index.html; do
			if [ -s "$index" ]; then
				source_dir="${index%/index.html}"
				break
			fi
		done
		[ -n "$source_dir" ] || return 1
		mkdir -p "$DASHBOARD_STAGE" &&
			cp -a "$source_dir/." "$DASHBOARD_STAGE/" &&
			rm -f "$DASHBOARD_STAGE/.etag" &&
			printf '%s\n' "$version" > "$DASHBOARD_STAGE/dashboard.ver" &&
			chmod -R a+rX "$DASHBOARD_STAGE" || return 1
		mv "$DASHBOARD_DIR" "$backup_dir" || return 1
		if ! mv "$DASHBOARD_STAGE" "$DASHBOARD_DIR"; then
			mv "$backup_dir" "$DASHBOARD_DIR" || warn "Unable to restore the dashboard; backup retained at $backup_dir."
			return 1
		fi
		rm -rf "$backup_dir"
		echo "HomeProxy dashboard: $version"
	}

	mkdir -p "$RESOURCES_DIR" "$DASHBOARD_DIR" || return 1
	update_failed=0
	if ! update_rule_set geoip_cn "$GEOIP_SOURCE" "$GEOIP_VERSION_URL"; then
		warn "Failed to update HomeProxy geoip resource; continuing."
		update_failed=1
	fi
	if ! update_rule_set geosite_cn "$GEOSITE_SOURCE" "$GEOSITE_VERSION_URL"; then
		warn "Failed to update HomeProxy geosite; continuing."
		update_failed=1
	fi
	if ! update_dashboard; then
		warn "Failed to update HomeProxy dashboard; continuing."
		update_failed=1
	fi

	return "$update_failed"
)

HP_DIR="$(find "$PKG_PATH" -maxdepth 3 -type d -iname '*homeproxy*' -print -quit 2>/dev/null)"
if [ -n "$HP_DIR" ]; then
	echo " "
	if hp_preset_resources "$HP_DIR"; then
		echo "homeproxy data has been updated!"
	else
		echo "homeproxy resource preset completed with errors; continuing!"
	fi
fi

# =================================================================
# 2b. 预置 ndisc6 源码（上游 remlab.net 已全部 410 Gone）
# =================================================================
# 背景：QModem 的 application/ndisc6 用 PKG_VERSION=1.0.2、
# PKG_SOURCE_URL=http://www.remlab.net/files/ndisc6，且**没有 PKG_HASH**。
# 该站点现在对 1.0.2 / 1.0.3 / 1.0.4 一律返回 410 Gone，OpenWrt 与
# ImmortalWrt 的 sources 镜像也都没有这个文件（实测全部 404 / 403），
# 于是 make download 把所有镜像遍历一遍后失败，CPE 目标在编译阶段挂掉：
#   make[3]: *** [Makefile:96: .../dl/ndisc6-1.0.2.tar.bz2] Error 2
#   ERROR: package/feeds/qmodem/ndisc6 failed to build.
#
# 不能简单把 QModem 的 ndisc6 choice 关掉：modem_dial.sh 在 IPv4v6 双栈
# 拨号时会调用 `rdisc6 $origin_device &` / `ndisc6 fe80::1 $origin_device &`
# 主动触发 IPv6 路由/邻居发现。
#
# 方案：用 web.archive.org 的原始文件快照预置到 dl/，让 make download 直接命中。
#   注意 URL 必须带 id_ 后缀，否则返回的是带工具栏的 HTML 页面，tar 解不开。
# 只在装了 qmodem feed 的目标（CPE）执行，其他目标完全不受影响。
if [ -d "$FEEDS_DIR/qmodem" ]; then
	NDISC6_VER="1.0.2"
	NDISC6_DL="$WRT_DIR/dl/ndisc6-${NDISC6_VER}.tar.bz2"
	NDISC6_URL="https://web.archive.org/web/2020id_/https://www.remlab.net/files/ndisc6/ndisc6-${NDISC6_VER}.tar.bz2"
	# 实测下载验证过的 SHA256（239249 字节，bzip2 tar，顶层目录 ndisc6-1.0.2/，102 个条目）
	NDISC6_SHA="6acec8a0cb9efa3ac98456f46c3016aeec0598b0c7557c95242b5228ad62ca7a"
	if [ -s "$NDISC6_DL" ]; then
		echo "ndisc6 ${NDISC6_VER} already present in dl/, skip seeding."
	else
		mkdir -p "$WRT_DIR/dl"
		echo "ndisc6: upstream remlab.net is 410 Gone, seeding from web.archive.org ..."
		if curl -fsSL --retry 3 --connect-timeout 15 --max-time 180 \
			-o "$NDISC6_DL" "$NDISC6_URL"; then
			GOT_SHA=$(sha256sum "$NDISC6_DL" | cut -d' ' -f1)
			if [ "$GOT_SHA" = "$NDISC6_SHA" ]; then
				echo "ndisc6: seeded OK (sha256 verified)."
			else
				echo "WARNING: ndisc6 sha256 mismatch ($GOT_SHA != $NDISC6_SHA), discarding."
				rm -f "$NDISC6_DL"
			fi
		else
			echo "WARNING: ndisc6 seeding failed; ndisc6/rdisc6 download will fail later."
		fi
	fi
fi

# =================================================================
# 2c. 预置 honk-core 预编译二进制（绕过上游的 zig 现场编译）
# =================================================================
# 背景：honk 上游从 2026.11.03 起把 honk/Makefile 的 Build/Compile 改成
#
#     "$(CURDIR)/build_honk_core.sh" --if-needed "$(ARCH)" "$(CURDIR)/files/honk-core.bin"
#     $(INSTALL_BIN) "$(CURDIR)/files/honk-core.bin" "$(PKG_INSTALL_DIR)/bin/honk-core"
#
# 该脚本用 zig 交叉编译 Rust + eBPF，要求 PATH 里有 zig / bpf-linker / cargo，
# zig 版本还需与上游 pins.env 精确相等，另加 rustup+nightly+rust-src+llvm-tools。
# GitHub runner 上这些都没有，于是每个目标都报 ERROR: zig not found in PATH。
#
# 曾经的做法是把 Packages.sh 里的 honk 固定到 honk_415.3_pre1-r1（旧版走预编译
# tarball）。但上游几小时后把该 tag 和 release 一并删除了，clone 直接报
# `Remote branch honk_415.3_pre1-r1 not found in upstream origin` —— 固定 tag
# 不可靠，上游随时会清。上游保留了每个 release 的 ipk/apk（内含预编译
# honk-core），所以改为：从最新 release 的 ipk 里取出静态二进制，放到
# files/honk-core.bin，并且【不放 .stamp】。
#
# build_honk_core.sh 的逻辑是 --if-needed 时若 bin 存在且【无 stamp】就直接
# `using prebuilt honk-core (no stamp)` 并 exit 0，随后 Makefile 把这个 bin
# 安装到 /usr/bin/honk-core —— 整条 zig/rust 链路被跳过。
#
# 另一个上游缺陷顺带修掉：该脚本的 arch 白名单只有
#   aarch64 | aarch64_generic | x86_64
# 而 ipq60xx 等目标是 aarch64_cortex-a53，且这个 case 检查排在 prebuilt 判断
# 【之前】，不先放宽的话即使预置了 bin 也会在 case 处 exit 1。
HONK_PKG_DIR="$(find "$PKG_PATH" -maxdepth 2 -type d -name honk -print -quit 2>/dev/null)"
if [ -n "$HONK_PKG_DIR" ] && [ -f "$HONK_PKG_DIR/build_honk_core.sh" ]; then
	echo "honk: upstream builds core via zig (absent on runner), seeding prebuilt binary"

	if grep -q '^  aarch64|aarch64_generic|aarch64-unknown-linux-musl)$' "$HONK_PKG_DIR/build_honk_core.sh" 2>/dev/null; then
		sed -i 's#^  aarch64|aarch64_generic|aarch64-unknown-linux-musl)$#  aarch64|aarch64_*|aarch64-unknown-linux-musl)#' \
			"$HONK_PKG_DIR/build_honk_core.sh"
		echo "honk: relaxed build_honk_core.sh arch match to accept aarch64_*"
	fi

	# 注意：上游 2026-11-08 起改了 asset 命名——arch 段从
	#   honk-<ver>-aarch64_generic-aarch64_generic-openwrt-24.10.x.ipk
	# 变成
	#   honk_<ver>_aarch64_generic-openwrt-24.10.8.ipk
	# 即重复的 arch 名塌缩成一个。用单名匹配可同时兼容新旧两种写法
	# （jq contains 是子串匹配，旧名的 -arch-arch 也包含单个 arch）。
	# 若写成 aarch64_generic-aarch64_generic 则新命名一个都匹配不上，
	# url 变 <none>，退回 zig 现场编译，最终 Compile Firmware 失败。
	case "${WRT_TARGET:-}" in
		x86) HONK_ASSET_ARCH="x86_64" ;;
		*)   HONK_ASSET_ARCH="aarch64_generic" ;;
	esac

	# 关键：上游 2026-11-28 起重构了 honk 包结构，仓库里不再提供 files/ 目录
	# （honk/ 下只剩 Makefile、build_honk_core.sh、honk_toolchain.sh）。
	# 旧版 files/ 里除 honk-core.bin 外的 config.d/ config.dae/ honk.config/
	# honk.init 也已移除 —— 新版 Package/honk/install 只安装 usr/bin/honk-core，
	# 不再引用那些文件，所以它们不是缺失，是不再需要。
	#   build_honk_core.sh 自己在编译路径里会 mkdir -p 目标目录（其 L161），
	# 但预置路径不经过那里，因此这里必须自己建目录，否则 cp 直接失败：
	#   cp: cannot create regular file '.../files/honk-core.bin': No such file or directory
	# 随后 build_honk_core.sh --if-needed 发现 bin 不存在，退回 zig 现场
	# 编译（runner 无 zig）→ Compile Firmware exit 2。
	mkdir -p "$HONK_PKG_DIR/files"
	# ★2026-12-08 关键变更：上游 commit 08d2acc7（05:05Z，
	# "fix(build): validate cached core artifacts and version metadata"）
	# 把 build_honk_core.sh 的复用判据【反转】了：
	#   旧逻辑：bin 存在 && 无 stamp          → 复用（exit 0）
	#   新逻辑：bin 存在 && stamp 存在且匹配  → 复用；无 stamp → 判定 stale
	#           → 打印 "Invalid or stale honk metadata/binary; rebuilding"
	#           → 走 zig + cargo-zigbuild + bpf-linker + nightly 现场编译
	#           → runner 无这些工具链 → Compile Firmware exit 2
	# 所以「不放 stamp」从帮忙变成了致命伤。现在必须在预置完成后按上游算法
	# 写出一份内容完全匹配的 stamp（格式 format=2），见下方 2d 段。
	# 现象对照：同一 commit 5527132 在 12-02 全部成功、12-08 全部失败，
	# 差别只在上游脚本这 48 行，代码未变。
	HONK_BIN="$HONK_PKG_DIR/files/honk-core.bin"

	if [ -s "$HONK_BIN" ]; then
		echo "honk: prebuilt honk-core already present, skip seeding"
	else
		# luci-app-honk 是 public 仓库，匿名读 API 即可（限额 60 次/小时，
		# 本流程只查一次）。优先匿名：Actions 的 GITHUB_TOKEN 只对当前仓库
		# 有权限，带上去查第三方仓库反而是噪音；仅在匿名失败（限流）时才
		# 用 token 兜底重试。
		HONK_API="https://api.github.com/repos/QiuSimons/luci-app-honk/releases/latest"
		HONK_JSON="$(curl -fsSL --max-time 60 \
			-H "Accept: application/vnd.github+json" "$HONK_API" 2>/dev/null)"
		if [ -z "$HONK_JSON" ] && [ -n "${GITHUB_TOKEN:-}" ]; then
			echo "honk: anonymous API call returned nothing, retrying with token"
			HONK_JSON="$(curl -fsSL --max-time 60 \
				-H "Authorization: Bearer ${GITHUB_TOKEN}" \
				-H "Accept: application/vnd.github+json" "$HONK_API" 2>/dev/null)"
		fi
		# 关键：上游自 2026-11-28 起把 dae 与 honk 合并进同一个 release
		# （tag: daeuniverse_*_honk_*_dae_*），assets 里两者命名结构完全相同：
		#   dae_2026.11.28.a2cc108-r1_aarch64_generic-openwrt-24.10.8.ipk
		#   honk_2026.11.28.912157f-r1_aarch64_generic-openwrt-24.10.8.ipk
		# 只靠 "-openwrt-*.ipk$" + contains(arch) 会同时命中两者，且 dae 按
		# 字母序排在前面，head -n1 会取到 dae 的 ipk → 解包找不到
		# usr/bin/honk-core → 预置失败 → 退回 zig 现场编译 → Compile
		# Firmware exit 2。必须用 startswith("honk") 锁死包名。
		HONK_URL="$(printf '%s' "$HONK_JSON" \
			| jq -r --arg a "$HONK_ASSET_ARCH" \
			  '.assets[]? | select(.name | startswith("honk")) | select(.name | test("-openwrt-[0-9.]+\\.ipk$")) | select(.name | contains($a)) | .browser_download_url' \
			2>/dev/null | head -n1)"

		HONK_TMP="$(mktemp -d)"
		if [ -n "$HONK_URL" ] && \
		   curl -fsSL --retry 3 --connect-timeout 15 --max-time 300 \
		     -o "$HONK_TMP/honk.ipk" "$HONK_URL"; then
			# OpenWrt 24.10 起的 ipk 是 gzip 压缩的 tar（含 debian-binary /
			# data.tar.gz / control.tar.gz），不是老的 ar 归档，不能用 ar x。
			# 注意成员名带 './' 前缀（./debian-binary、./data.tar.gz），
			# 全量解出后按相对路径引用，避免按成员名精确匹配踩空。
			tar xzf "$HONK_TMP/honk.ipk" -C "$HONK_TMP" 2>/dev/null
			[ -f "$HONK_TMP/data.tar.gz" ] && \
				tar xzf "$HONK_TMP/data.tar.gz" -C "$HONK_TMP" ./usr/bin/honk-core 2>/dev/null
			if [ -s "$HONK_TMP/usr/bin/honk-core" ]; then
				cp -f "$HONK_TMP/usr/bin/honk-core" "$HONK_BIN"
				chmod +x "$HONK_BIN"
				echo "honk: seeded $(du -h "$HONK_BIN" | cut -f1) honk-core from $(basename "$HONK_URL")"
				echo "honk: sha256 $(sha256sum "$HONK_BIN" | cut -d' ' -f1)"
			else
				echo "WARNING: honk-core not found inside downloaded ipk"
			fi
		else
			echo "WARNING: failed to fetch honk ipk (url='${HONK_URL:-<none>}'); build will fail at the zig check"
			# 诊断增强：把上游实际提供的 asset 列出来，这样下次命名再变时
			# 能直接从 CI 日志看出该改哪个匹配串，不必再翻 API。
			echo "honk: 期望 arch='$HONK_ASSET_ARCH'，上游 release 实际提供："
			printf '%s' "$HONK_JSON" \
			  | jq -r '.assets[]?.name' 2>/dev/null | sed 's/^/  honk:   /' | head -20
		fi
		rm -rf "$HONK_TMP"
	fi

	# ---------------------------------------------------------------
	# 2d. 生成 build_honk_core.sh 认可的 .stamp（上游 2026-12-08 起必需）
	# ---------------------------------------------------------------
	# 必须严格照抄上游 artifact_metadata 的拼装方式，任一字段不符即被判
	# stale 而强制现场编译：
	#   BUILD_METADATA = format=2 / core=honk / source_url / revision /
	#                    target / recipe=sha256(build_honk_core.sh) /
	#                    toolchain_recipe=sha256(honk_toolchain.sh) /
	#                    RUSTFLAGS / CARGO_ENCODED_RUSTFLAGS
	#   stamp 文件     = BUILD_METADATA 换行 + sha256=<bin 的 sha256>
	# 两个 sha256 都是在「当前 checkout 的文件」上算的，与编译时读到的是
	# 同一份，所以能对上；arch 放宽补丁已在上方执行，必须先补丁后算 hash。
	if [ -s "$HONK_BIN" ]; then
		HONK_SRC_URL="$(sed -n 's/^[[:space:]]*HONK_SRC_URL:=//p' "$HONK_PKG_DIR/Makefile" 2>/dev/null | head -n 1)"
		HONK_SRC_VER="$(sed -n 's/^[[:space:]]*HONK_SRC_VERSION:=//p' "$HONK_PKG_DIR/Makefile" 2>/dev/null | head -n 1)"
		case "${WRT_TARGET:-}" in
			x86) HONK_RUST_TARGET="x86_64-unknown-linux-musl" ;;
			*)   HONK_RUST_TARGET="aarch64-unknown-linux-musl" ;;
		esac
		if [ -n "$HONK_SRC_URL" ] && [ -n "$HONK_SRC_VER" ] && \
		   [ -f "$HONK_PKG_DIR/build_honk_core.sh" ] && \
		   [ -f "$HONK_PKG_DIR/honk_toolchain.sh" ]; then
			HONK_META="$(printf '%s\n' 'format=2' 'core=honk' \
				"source_url=$HONK_SRC_URL" "revision=$HONK_SRC_VER" \
				"target=$HONK_RUST_TARGET" \
				"recipe=$(sha256sum "$HONK_PKG_DIR/build_honk_core.sh" | cut -d' ' -f1)" \
				"toolchain_recipe=$(sha256sum "$HONK_PKG_DIR/honk_toolchain.sh" | cut -d' ' -f1)" \
				"RUSTFLAGS=${RUSTFLAGS:-}" "CARGO_ENCODED_RUSTFLAGS=${CARGO_ENCODED_RUSTFLAGS:-}")"
			printf '%s\nsha256=%s\n' "$HONK_META" \
				"$(sha256sum "$HONK_BIN" | cut -d' ' -f1)" > "$HONK_BIN.stamp"
			echo "honk: wrote stamp target=$HONK_RUST_TARGET revision=$HONK_SRC_VER"
		else
			echo "WARNING: honk source metadata incomplete (Makefile/scripts missing);"
			echo "WARNING: stamp not written -> build_honk_core.sh will rebuild and fail."
		fi
	fi
fi

# =================================================================
# 3. 主题与 UI 界面定制
# =================================================================

# 关闭 GnuTLS 的 TPM2 自动探测，避免引入未声明的 TSS2 依赖
# 同步自上游 66760ee。gnutls 的 Makefile 里 CONFIG_GNUTLS_TPM 只控制
# --without-tpm（TPM 1.2），TPM 2.0 的 --without-tpm2 无人管：构建环境
# 里若存在 tss2 库，configure 会自动探测并链接它，而 DEPENDS 未声明 ——
# 编译期静默通过，运行期 libgnutls 加载 libtss2 失败才是真正代价。
GNUTLS_MK="$FEEDS_DIR/packages/libs/gnutls/Makefile"
if [ -f "$GNUTLS_MK" ] && ! grep -q 'without-tpm2' "$GNUTLS_MK"; then
	sed -i '/package.mk/a CONFIGURE_ARGS += --without-tpm2' "$GNUTLS_MK" && \
		echo "gnutls TPM2 auto-detection has been disabled!"
fi

# 修改 argon 主题字体和颜色
ARGON_CONF="$(find "$PKG_PATH" -type f -path "*/luci-app-argon-config/root/etc/config/argon" -print -quit 2>/dev/null)"
if [ -f "$ARGON_CONF" ]; then
	sed -i "s/primary '.*'/primary '#31a1a1'/g; s/'0.2'/'0.5'/g; s/'none'/'bing'/g; s/'600'/'normal'/g" "$ARGON_CONF" && \
		echo "theme-argon has been customized!"
fi

# 修改 aurora 菜单式样
# 用 find 定位模板目录并以其为守卫：上游 66760ee 把守卫从「包目录存在」
# 改成「目标文件存在」，避免包存在但模板路径变动时 sed/find 白跑一趟。
AURORA_DIR="$(find "$PKG_PATH" -type d -path "*/luci-app-aurora-config/root/usr/share/aurora" -print -quit 2>/dev/null)"
if [ -d "$AURORA_DIR" ]; then
	find "$AURORA_DIR" -type f -name '*.template' -exec \
		sed -i "s/nav_type '.*'/nav_type 'dropdown'/g; s/struct_radius_base '.*'/struct_radius_base '0.125rem'/g" {} + 2>/dev/null && \
		echo "theme-aurora has been customized!"
fi

# 修复 vantage 表单说明宽度和进度条标签字体
# 同步自上游 66760ee（该提交本身只做了路径变量化重构，本段内容与之等价）。
# 修复 anothaDev/luci-theme-vantage 两个上游缺陷：
#   #51 表单说明 max-width 76ch/80ch/70ch 过宽，挤压窄屏
#   #52 进度条标签强制 font: 500 ... var(--mono)，与原主题字族不一致
VANTAGE_CSS="$(find "$PKG_PATH" -type f -path "*/luci-theme-vantage/luci-theme-vantage/htdocs/luci-static/vantage/vantage.css" -print -quit 2>/dev/null)"
if [ -f "$VANTAGE_CSS" ]; then
	sed -i \
		-e '/^\.cbi-map-descr {/,/^}/ { /max-width: 76ch;/d; }' \
		-e 's/^\(\.cbi-section-descr { \)max-width: 80ch; /\1/' \
		-e '/^\.cbi-value-description {/,/^}/ { /max-width: 70ch;/d; }' \
		-e '/^\/\* progress bars: thin track/,$ { /^\.cbi-progressbar::before {/,/^}/ { s/^[[:space:]]*font: 500 var(--fs-micro)\/1\.2 var(--mono);/	font: inherit; line-height: normal;/; } }' \
		"$VANTAGE_CSS" && echo "theme-vantage has been customized!"
fi

# 注：原「修改 mini-diskmanager 菜单位置」补丁段已移除。
# 上游 1d5d27c 把包从 4IceG/luci-app-mini-diskmanager 换成
# VIKINGYFY/packages 的 luci-app-diskmanager（PKG_NAME 也变了），
# 旧补丁靠 find -name "luci-app-mini-diskmanager.json" 定位，改名后
# 必然找不到、静默失效；而新包的菜单本来就是 admin/system/diskmanager，
# 不需要把 services 改成 system。故整段删除而非改文件名。

# =================================================================
# 4. Tailscale & sing-box 启动脚本与 Makefile 兼容配置
# =================================================================
echo "Applying Tailscale & sing-box compatibility fixes..."
mkdir -p "$FILES_DIR/etc/config" "$FILES_DIR/etc/init.d" "$FILES_DIR/etc/rc.d" "$FILES_DIR/etc/uci-defaults"

# =================================================================
# BBR 官方推荐组合: fq 队列调度 + bbr 拥塞控制
# =================================================================
# bbr 部分由 kmod-tcp-bbr 包自动完成（自带 /etc/sysctl.d/12-tcp-bbr.conf
# 且 AUTOLOAD 自动加载 tcp_bbr 模块），此处仅补 fq 队列调度。
# fq 由 kmod-sched 包提供的 sch_fq.ko 实现，需在 GENERAL.txt 中启用
# CONFIG_PACKAGE_kmod-sched=y。
# 文件名用 99- 前缀，确保在 sysctl.d 中按字典序最后加载，避免被覆盖。
mkdir -p "$FILES_DIR/etc/sysctl.d"
echo "net.core.default_qdisc=fq" > "$FILES_DIR/etc/sysctl.d/99-default-qdisc.conf"
echo "fq qdisc (BBR recommended) preset applied!"

cat > "$FILES_DIR/etc/config/tailscale" << 'EOF'
config tailscale 'main'
	option enabled '1'
	option port '41641'
	option fw_mode 'nftables'
	option config_path '/etc/tailscale'

config settings
	option service_enabled '1'
	option log_stdout '1'
	option log_stderr '1'
EOF

cat > "$FILES_DIR/etc/init.d/tailscale" << 'EOF'
#!/bin/sh /etc/rc.common

START=95
USE_PROCD=1
PROGD=/usr/sbin/tailscaled

start_service() {
    config_load tailscale
    local enabled fw_mode port config_path
    
    config_get_bool enabled 'main' enabled 1
    config_get fw_mode 'main' fw_mode 'nftables'
    config_get port 'main' port '41641'
    config_get config_path 'main' config_path '/etc/tailscale'

    [ "$enabled" -eq 0 ] && return 0

    mkdir -p /var/run/tailscale
    mkdir -p "$config_path"

    $PROGD --cleanup
    procd_open_instance
    # 【关键 1】用 `env` 命令在命令行前缀注入环境变量，而不是依赖 procd 的 env。
    # 原因：procd 的 `procd_set_param env` 是「设置整个 env 列表」而非追加
    # （procd.sh 的 _procd_add_table 每次都 json_add_object 一个同名 object，
    #  procd 解析时后者覆盖前者）。曾在同一 instance 内连续调用两次：
    #     procd_set_param env TS_DEBUG_FIREWALL_MODE="$fw_mode"
    #     procd_set_param env TS_NO_LOGS_NO_SUPPORT=true
    # 结果前者被后者整个覆盖，TS_DEBUG_FIREWALL_MODE 丢失。
    # 后果取决于 tailscale 版本：
    #   - 1.80.3（如 24.10 feed）：回落到默认 iptables 模式，而本固件只有
    #     nftables、没有 iptables 命令 → 启动即崩（procd crash loop）：
    #       wgengine.NewUserspaceEngine(tun "tailscale0") error:
    #         router.Up: setting netfilter mode:
    #         exec: "iptables": executable file not found in $PATH
    #   - 1.102.3（如 25.12 feed）：新版能自行检测并降级到 nftables，暂不显形，
    #     但我们仍丧失了对防火墙模式的显式控制。
    # 命令行 env 前缀不受 procd 行为影响，故作为首选方式。
    procd_set_param command /usr/bin/env \
        TS_DEBUG_FIREWALL_MODE="$fw_mode" \
        TS_NO_LOGS_NO_SUPPORT=true \
        $PROGD \
        --port "$port" \
        --state "$config_path/tailscaled.state" \
        --socket /var/run/tailscale/tailscaled.sock

    # 【关键 2】procd 的 env 也一并设置（双重保险），但必须一次调用传全部变量，
    # 绝不可拆成多次 procd_set_param env（会互相覆盖，见上）。
    procd_set_param env \
        TS_DEBUG_FIREWALL_MODE="$fw_mode" \
        TS_NO_LOGS_NO_SUPPORT=true

    procd_set_param respawn
    procd_close_instance
}

stop_service() {
    $PROGD --cleanup
    rm -rf /var/run/tailscale
}
EOF
chmod +x "$FILES_DIR/etc/init.d/tailscale"

ln -sf ../init.d/tailscale "$FILES_DIR/etc/rc.d/S95tailscale"

cat > "$FILES_DIR/etc/uci-defaults/99-force-tailscale" << 'EOF'
#!/bin/sh
/etc/init.d/tailscale enable
/etc/init.d/tailscale start
exit 0
EOF
chmod +x "$FILES_DIR/etc/uci-defaults/99-force-tailscale"

# 修复 Tailscale Makefile
# 上游 install 段会装 ./files//tailscale.init 与 ./files//tailscale.conf
# （注意双斜杠），而本脚本下方已自行生成 /etc/init.d/tailscale 与
# /etc/config/tailscale，两者会冲突。此处删除上游那两行，让自定义版本生效。
# 日志会打印实际命中与否，避免静默空转：
#   "patched"    = 找到并删除了上游行
#   "already ok" = 上游已无该行（幂等，可能上游已改）
for TS_FILE in $(find "$PKG_PATH" "$FEEDS_DIR" -type f -path "*/tailscale/Makefile" 2>/dev/null); do
	[ -f "$TS_FILE" ] || continue
	if grep -q '/files' "$TS_FILE"; then
		sed -i '/\/files/d' "$TS_FILE"
		echo "tailscale Makefile patched (removed upstream ./files install lines): $TS_FILE"
	else
		echo "tailscale Makefile already ok (no ./files lines): $TS_FILE"
	fi
done

# 修复 luci-app-tailscale-community 的未声明变量
# 上游 748a6af 重构设备表格时误删了两个声明，导致前端抛 ReferenceError：
#   - lastDevicesStatus: 过滤框输入时触发
#   - peerTableHeaders:  渲染设备表格表头时触发
for TS_VIEW in $(find "$PKG_PATH" "$FEEDS_DIR" -type f -path "*/resources/view/tailscale.js" 2>/dev/null); do
	[ -f "$TS_VIEW" ] || continue

	# 1) lastDevicesStatus：在 "let map;" 后注入声明
	# 上游 d9a3954 已补回该声明，正常情况下此处为幂等跳过；
	# 跳过时也打印日志，以免与"从未执行"混淆。
	if ! grep -q 'let lastDevicesStatus' "$TS_VIEW"; then
		if grep -q '^let map;' "$TS_VIEW"; then
			sed -i 's/^let map;/let map;\nlet lastDevicesStatus = null;/' "$TS_VIEW" && \
				echo "tailscale.js: lastDevicesStatus declaration injected! ($TS_VIEW)"
		else
			echo "warning: tailscale.js: lastDevicesStatus injection point not found; skipping ($TS_VIEW)"
		fi
	else
		echo "tailscale.js: lastDevicesStatus already present, skip (upstream ok): $TS_VIEW"
	fi

	# 2) peerTableHeaders：在 "let map;" 后注入完整表头定义（8 列，与 renderPeerRows 对齐）
	if ! grep -q 'const peerTableHeaders' "$TS_VIEW"; then
		if grep -q '^let map;' "$TS_VIEW"; then
			sed -i '/^let map;/a\
const peerTableHeaders = [\
	{ text: _('"'"'Status'"'"'), style: '"'"'width: 80px;'"'"' },\
	{ text: _('"'"'Hostname'"'"') },\
	{ text: _('"'"'Tailscale IP'"'"') },\
	{ text: _('"'"'OS'"'"') },\
	{ text: _('"'"'Connection Info'"'"') },\
	{ text: _('"'"'RX'"'"') },\
	{ text: _('"'"'TX'"'"') },\
	{ text: _('"'"'Last Seen'"'"') }\
];' "$TS_VIEW" && \
				echo "tailscale.js: peerTableHeaders declaration injected! ($TS_VIEW)"
		else
			echo "warning: tailscale.js: peerTableHeaders injection point not found; skipping ($TS_VIEW)"
		fi
	else
		echo "tailscale.js: peerTableHeaders already present, skip (upstream ok): $TS_VIEW"
	fi
done

# 修复 sing-box Makefile，注入 Build/Prepare 钩子
for SB_FILE in $(find "$PKG_PATH" "$FEEDS_DIR" -type f -path "*/sing-box/Makefile" 2>/dev/null); do
	if [ -f "$SB_FILE" ]; then
		echo "Injecting Build/Prepare hook into sing-box Makefile: $SB_FILE"
		sed -i '/define Build\/Prepare/,/endef/d' "$SB_FILE"
		cat << 'EOF' >> "$SB_FILE"

define Build/Prepare
	$(call Build/Prepare/Default)
	find $(PKG_BUILD_DIR) -type f -name "*.go" -exec sed -i '/go:linkname.*connPool/d' {} + 2>/dev/null || true
	find $(PKG_BUILD_DIR) -type f -name "*.go" -exec sed -i '/func ResetTransport/,/^}/c\func ResetTransport(t *http2.Transport) {}' {} + 2>/dev/null || true
endef
EOF
	fi
done

# =================================================================
# 5. 语言与编译器修复 (Rust & Golang 工具链钩子)
# =================================================================
# 修复 Rust 编译
RUST_FILE="$(find "$FEEDS_DIR/packages" -maxdepth 3 -type f -wholename '*/rust/Makefile' -print -quit 2>/dev/null)"
if [ -f "$RUST_FILE" ]; then
	sed -i 's/ci-llvm=true/ci-llvm=false/g' "$RUST_FILE" 2>/dev/null && echo "rust has been fixed!"
fi

# 从官方 master 提取最新 Golang 并解除本地锁死 (GOTOOLCHAIN=auto)
if [ -d "$FEEDS_DIR/packages/lang" ]; then
	echo "Fetching latest Golang from openwrt/packages master branch..."
	rm -rf "$FEEDS_DIR/packages/lang/golang"
	rm -rf "$WRT_DIR/tmp/openwrt-packages-go"

	git clone --depth=1 https://github.com/openwrt/packages.git "$WRT_DIR/tmp/openwrt-packages-go"
	if [ -d "$WRT_DIR/tmp/openwrt-packages-go/lang/golang" ]; then
		mv "$WRT_DIR/tmp/openwrt-packages-go/lang/golang" "$FEEDS_DIR/packages/lang/golang"
		echo "Golang source code replaced successfully."
	fi
	rm -rf "$WRT_DIR/tmp/openwrt-packages-go"

	find "$FEEDS_DIR/packages/lang/golang" -type f -exec sed -i 's/GOTOOLCHAIN=local/GOTOOLCHAIN=auto/g' {} + 2>/dev/null || true

	if [ -x "$WRT_DIR/scripts/feeds" ]; then
		"$WRT_DIR/scripts/feeds" install -a golang
	fi
fi

# golang-build.sh 通用编译前置钩子 —— 已禁用
#
# 历史：该钩子向 golang-build.sh 注入两行 sed，用于旧版 sing-box 的 workaround
#   a) 删除含 go:linkname.*connPool 的行
#   b) 把 func ResetTransport 的函数体替换为空实现
# 以及一行破坏性的 go.mod 改写（已在 880583a 移除）。
#
# 为何禁用（实测证据链）：
#   - 该钩子长期从未执行：CI 中 $GITHUB_WORKSPACE/wrt 是指向 /mnt/build_wrt 的
#     符号链接，GNU find 默认不递归进入符号链接起始路径，故 find 返回空。
#   - aecc371 为修此问题加了 find -L，钩子首次真正生效。随即连续两轮全量编译失败：
#       b5dde04: go.mod 被强行写成 go 1.25 + 删除 toolchain 行
#                -> "go: updates to go.mod needed" / "no Go files in .../.go_work/build"
#       880583a: 移除 go.mod 改写后，剩余 ResetTransport 补丁再次破坏源码
#                -> transport/v2rayhttp/force_close_legacy.go:30:6: missing function body
#                （sing-box 1.15.0-alpha.12 以 http2legacy tag 编译该文件，
#                 新版把 ResetTransport 拆分到独立文件，旧的 sed 区间匹配错位，
#                 留下签名删掉函数体）
#   - 反过来看：钩子不生效的那些周里 sing-box 一直编译正常，说明当前版本
#     不需要这些 workaround，上游早已自行处理。
#
# 结论：整体禁用注入。保留 find -L 与循环骨架，便于日后确需时按新版本重写。
for GBS in $(find -L "$WRT_DIR" -type f -name "golang-build.sh" 2>/dev/null); do
	echo "golang-build.sh hook disabled, skipping (upstream workarounds obsolete): $GBS"
	continue
done

# 删除冲突的 ovpn-dco 包
# 注：此处删除已移至 WRT-CORE.yml 的 Update Feeds 步骤（feeds update 之后、
# feeds install 之前）并在删除后重建索引。原因：feeds update 会立即生成
# feeds/packages.index，而 feeds install / defconfig 读的是索引文件；
# 在 Handles.sh（Custom Packages 步骤，晚于 feeds update）里 rm 目录，
# 索引里仍保留 ovpn-dco 条目，故 defconfig 依旧报
# "WARNING: Not overriding core package 'ovpn-dco'; use -f to force"（实测 4 次）。
if [ -d "$FEEDS_DIR/packages/kernel/ovpn-dco" ]; then
	echo "warning: ovpn-dco still present in feed; removal should happen in Update Feeds step"
fi

# =================================================================
# 6. 无线与 5G 模组驱动内核兼容修复 (MT76 / QMI WWAN / Qualcomm NSS)
# =================================================================
# A. 动态修复 MT76 无线驱动适配 Linux 6.18+ mac80211 API (解决静态补丁 Hunk Failed 冲突)
for MT76_MK in $(find "$PKG_PATH" "$FEEDS_DIR" -type f -path "*/kernel/mt76/Makefile" 2>/dev/null); do
	if [ -f "$MT76_MK" ]; then
		echo "Injecting dynamic Prepare hook into mt76 Makefile: $MT76_MK"
		rm -f "$(dirname "$MT76_MK")/patches/999-fix-mac80211-fils-discovery-api.patch"
		sed -i '/define Build\/Prepare/,/endef/d' "$MT76_MK"
		cat << 'EOF' >> "$MT76_MK"

define Build/Prepare
	$(call Build/Prepare/Default)
	find $(PKG_BUILD_DIR) -type f -name "*.c" -exec sed -i 's/ieee80211_get_fils_discovery_tmpl(hw, vif)/ieee80211_get_fils_discovery_tmpl(hw, vif, 0)/g' {} + 2>/dev/null || true
	find $(PKG_BUILD_DIR) -type f -name "*.c" -exec sed -i 's/ieee80211_get_unsol_bcast_probe_resp_tmpl(hw, vif)/ieee80211_get_unsol_bcast_probe_resp_tmpl(hw, vif, 0)/g' {} + 2>/dev/null || true
endef
EOF
	fi
done

# B. 批量修复 5G 模块驱动 (Fibocom / Quectel / SIMCom) 适配 Linux 6.6+ u64_stats API
if [ -d "package" ]; then
	echo "Patching all QMI WWAN drivers (qmi_wwan*.c) for Linux 6.6+..."
	find package/ -type f -name "qmi_wwan*.c" -exec sed -i 's/u64_stats_fetch_begin_irq/u64_stats_fetch_begin/g' {} + 2>/dev/null || true
	find package/ -type f -name "qmi_wwan*.c" -exec sed -i 's/u64_stats_fetch_retry_irq/u64_stats_fetch_retry/g' {} + 2>/dev/null || true
fi

# C. 修复高通 IPQ60XX 平台下 NSS ECM 与 QModem RawIP 符号冲突
if [ -d "package/qca-nss/qca-nss-ecm" ]; then
	echo "Patching IPQ60XX qca-nss-ecm for QModem RawIP compatibility..."
	sed -i 's/ECM_INTERFACE_RAWIP_ENABLE=y/ECM_INTERFACE_RAWIP_ENABLE=n/g' package/qca-nss/qca-nss-ecm/Makefile 2>/dev/null || true
	find package/qca-nss/qca-nss-ecm/ -type f -name "Makefile" -exec sed -i 's/ECM_DRIVER_RMNET_ENABLE=y/ECM_DRIVER_RMNET_ENABLE=n/g' {} + 2>/dev/null || true
fi

# =================================================================
# 7. 目标架构级硬件与 DTS 补丁 (DAED / Qualcommax)
# =================================================================
# 针对启用 BTF 的目标自动扩大内核分区，并调整 BRBE
#
# 判定方式改为直接检测目标 Config 是否启用 CONFIG_KERNEL_DEBUG_INFO_BTF=y，
# 而不是靠 target 名字匹配（旧写法 *DAED* 曾漏掉 IPQ60XX-WIFI-NO-DAE 与
# IPQ60XX-WIFI-NO-HONK，因为它们的名字里不含 "DAED"）。这样今后任何新增的
# 启用 BTF 的 target 都会自动扩容，无需再改这里。
#
# 为何需要：开启 CO-RE BTF 后内核镜像实测达 7701276 字节，而设备默认
# KERNEL_SIZE 为 6144k(6291456)，打包阶段直接报：
#   WARNING: Image file .../jdcloud_re-cs-07-uImage.itb is too big: 7701276 > 6291456
#   WARNING: Image file .../jdcloud_re-ss-01-uImage.itb is too big: 7701028 > 6291456
#   ERROR: target/linux failed to build.
# 注意这类超限报错后还会派生 "No such package: ath11k-firmware-*" 等看似无关的
# 错误（打包中断导致后续 step 拿不到产物），排查时应看第一个 WARNING。
#
# re-cs-07 与 re-ss-01 的 flash 布局均留有 12M 内核分区空间，扩到 12288k 安全。
#
# 为何列的是父定义而不是具体设备：link_nn6000-v1 / link_nn6000-v2 都只是
# "$(Device/link_nn6000-common)" 的变体，自身没有 KERNEL_SIZE 行，
# 所以 sed 匹配 "define Device/link_nn6000-v1" 段落时找不到可替换内容、静默无效，
# 导致 v2 仍用父定义的 6144k，打包报：
#   WARNING: Image file .../link_nn6000-v2-uImage.itb is too big: 7758892 > 6291456
#   make[5]: *** [...link_nn6000-v2-squashfs-sysupgrade.bin] Error 1
# 改为 sed 父定义 link_nn6000-common，v1/v2 及今后新增变体一并覆盖。
# link_nn6000-common 走 Device/EmmcImage（eMMC 介质，DTS 无固定分区表），
# KERNEL_SIZE 仅作为 factory.bin 的 pad-to 值，扩到 12M 不动硬件分区，安全。
TARGET_CONFIG_FILE="${GITHUB_WORKSPACE:-}/Config/${WRT_CONFIG}.txt"
if [ -f "$TARGET_CONFIG_FILE" ] && grep -q '^CONFIG_KERNEL_DEBUG_INFO_BTF=y' "$TARGET_CONFIG_FILE" 2>/dev/null; then
	echo "BTF enabled in $WRT_CONFIG, applying 12M kernel partition patch..."
	DAE_DEVICES=("jdcloud_re-cs-07" "jdcloud_re-ss-01" "link_nn6000-common")
	for DEV in "${DAE_DEVICES[@]}"; do
		for MK in ipq60xx.mk ipq807x.mk; do
			[ -f "$TARGET_DIR/linux/qualcommax/image/$MK" ] || continue
			grep -q "define Device/$DEV" "$TARGET_DIR/linux/qualcommax/image/$MK" || continue
			sed -i "/define Device\/$DEV/,/endef/ s/KERNEL_SIZE := .*/KERNEL_SIZE := 12288k/" \
				"$TARGET_DIR/linux/qualcommax/image/$MK"
			echo "  KERNEL_SIZE -> 12288k: $DEV (in $MK)"
		done
	done
	# 校验：确认父定义的 KERNEL_SIZE 确实改到了（sed 静默失效时给出可诊断的告警）
	_found=0; _ok=0
	for MK in ipq60xx.mk ipq807x.mk; do
		MKF="$TARGET_DIR/linux/qualcommax/image/$MK"
		[ -f "$MKF" ] || continue
		grep -q "define Device/link_nn6000-common" "$MKF" || continue
		_found=1
		if grep -A12 "define Device/link_nn6000-common" "$MKF" | grep -q "KERNEL_SIZE := 12288k"; then
			_ok=1
			echo "  VERIFIED: link_nn6000-common KERNEL_SIZE = 12288k (in $MK)"
		fi
	done
	if [ "$_found" -eq 0 ]; then
		echo "  NOTE: link_nn6000-common not in this source tree, skipped."
	elif [ "$_ok" -eq 0 ]; then
		echo "  WARNING: link_nn6000-common KERNEL_SIZE patch did NOT take effect!"
	fi

	if [ -f "$TARGET_DIR/linux/qualcommax/config-6.18" ]; then
		echo "# CONFIG_ARM64_BRBE is not set" >> "$TARGET_DIR/linux/qualcommax/config-6.18"
	fi
	echo "BTF target 12M kernel size & BRBE patch applied successfully!"
else
	echo "BTF not enabled for $WRT_CONFIG (or Config not found), skipping kernel size patch."
fi

# 修复 Linux 6.18 下 qualcommax 全局 DTB 编译报错
if [ -d "$TARGET_DIR/linux/qualcommax" ]; then
	find "$TARGET_DIR/linux/qualcommax/" -type f \( -name "*.dts" -o -name "*.dtsi" -o -name "*.patch" \) | xargs sed -i \
		-e 's/macaddr_lanlan_mac/lan_mac/g' \
		-e 's/macaddr_wanwan_mac/wan_mac/g' \
		-e 's/&macaddr_lan_mac/&lan_mac/g' \
		-e 's/&macaddr_wan_mac/&wan_mac/g' 2>/dev/null || true

	find "$TARGET_DIR/linux/qualcommax/" -type f \( -name "*.dtsi" -o -name "*.dts" \) | xargs sed -i \
		-e '/nvmem-cells = <&macaddr_wan/d' \
		-e '/nvmem-cells = <&macaddr_lan/d' 2>/dev/null || true
	echo "Qualcommax DTS has been fixed!"
fi

# 修复 qualcommax 设备定义引用了已被上游移除的 ath11k 固件包
# 上游 package/firmware/ath11k-firmware/Makefile 现只提供带 -ddwrt 后缀的固件包
# （以及 ipq5018-qcn6122），已移除无后缀的 ath11k-firmware-ipq6018 与
# ath11k-firmware-qcn9074。但 target/linux/qualcommax/image/ipq60xx.mk 中
# jdcloud_re-cs-07 的 DEVICE_PACKAGES 仍在用 "-pkg" 语法排除这两个已不存在的包，
# 导致固件打包阶段报：
#   ERROR: No such package: ath11k-firmware-ipq6018
#   ERROR: No such package: ath11k-firmware-qcn9074
#   make[5]: *** [...-squashfs-sysupgrade.bin] Error 1
#   ERROR: target/linux failed to build.
# 注意：只删除「后面紧跟空格或行尾」的裸包名项，-ddwrt 版本必须保留
# （模式用前瞻断言，避免把 -ath11k-firmware-ipq6018-ddwrt 误伤）。
for IPQ_MK in "$TARGET_DIR/linux/qualcommax/image/ipq60xx.mk" \
               "$TARGET_DIR/linux/qualcommax/image/ipq807x.mk"; do
	[ -f "$IPQ_MK" ] || continue
	if grep -qE '(^|[[:space:]])-ath11k-firmware-(ipq6018|qcn9074)([[:space:]]|$)' "$IPQ_MK"; then
		sed -i -E 's/(^|[[:space:]])-ath11k-firmware-ipq6018([[:space:]]|$)/\1\2/g; s/(^|[[:space:]])-ath11k-firmware-qcn9074([[:space:]]|$)/\1\2/g' "$IPQ_MK"
		echo "ath11k firmware ghost deps removed from $(basename "$IPQ_MK")"
	fi
done

# =================================================================
# 修复 x86 的 config-6.18 缺少新内核符号（上游 merge 6.18.67 后漏同步）
# =================================================================
# 现象：X86 / X86-M 编译时 target/linux 秒挂（Compile Firmware exit 2）：
#   make[5]: Entering directory '.../linux-6.18.67'
#     SYNC    include/config/auto.conf
#   * Restart config...
#     Smart Battery System (ACPI_SBS) [N/m/y/?] (NEW)
#   make[8]: *** [scripts/kconfig/Makefile:85: syncconfig] Error 1
#   make[5]: *** [.../Makefile:850: include/config/auto.conf] Error 2
#   make[3]: *** [Makefile:29: ....modules] Error 2
#   make[2]: *** [Makefile:12: compile] Error 2
#
# 根因：上游 2026-12-15 提交 33e2f3e
#   "chore: merge ImmortalWrt upstream through 78eb1c4aeb2 — Integrate
#    Linux 6.18.67"
# 把内核升到 6.18.67，却没有同步 target/linux/x86/config-6.18
# （该文件最后修改仍是 2026-08-24，4 个月没动过）。
# 新内核带来的符号在 config-6.18 里没有条目 → kconfig 判为 (NEW) →
# 非交互环境下等不到输入 → syncconfig 失败 → target/linux compile Error 2。
#
# 影响范围仅 x86：这 4 个符号都在 arch/x86 下（ACPI 智能电池、华硕 EC、
# 微星 EC、三星 Q10），其它平台（rockchip/qualcommax/mediatek/airoha）
# 没有它们，所以同批 MTK/QCA/AIROHA 全部 success、只有 OWRT 那条线挂。
#
# 缺失清单用 `make ARCH=x86 listnewconfig` 在整个内核树上实测得到，
# 共 4 个（不是 1 个 —— 只补 ACPI_SBS 的话下一轮会接着报
# SENSORS_ASUS_EC，要补就一次补全）：
#   CONFIG_ACPI_SBS / CONFIG_SENSORS_ASUS_EC / CONFIG_MSI_EC /
#   CONFIG_SAMSUNG_Q10
# 实测验证：给内核 .config 追加这 4 行后 listnewconfig 输出为空。
#
# 幂等：逐符号检查是否已有条目（=y / =m / =n 或 "# ... is not set" 都算），
# 已存在就跳过；上游自己修好之后这里自动变成 no-op，可以长期保留。
# 只对 x86 生效：其它 target 没有 target/linux/x86/config-6.18 这个文件。
# =================================================================
X86_KCONFIG_MISSING_SYMS="ACPI_SBS SENSORS_ASUS_EC MSI_EC SAMSUNG_Q10"
X86_KCONFIG_FILE="$TARGET_DIR/linux/x86/config-6.18"
if [ -f "$X86_KCONFIG_FILE" ]; then
	for X86_SYM in $X86_KCONFIG_MISSING_SYMS; do
		if ! grep -qE "^(# )?CONFIG_${X86_SYM}(=| is not set)" "$X86_KCONFIG_FILE"; then
			echo "# CONFIG_${X86_SYM} is not set" >> "$X86_KCONFIG_FILE"
			echo "x86 config-6.18: added missing symbol CONFIG_${X86_SYM}"
		fi
	done
fi

# =================================================================
# 修复 uboot-rockchip 的 InstallDev 判断（上游 12-15 merge 引入的变量陷阱）
# =================================================================
# 现象：E20C（rockchip / radxa_e20c）在 target/linux install 阶段失败：
#   make[5]: *** [.../tmp/immortalwrt-rockchip-armv8-radxa_e20c-squashfs-sysupgrade.img.gz] Error 1
#   dd: failed to open '.../staging_dir/target-aarch64_generic_musl/image/
#       radxa-e20c-rk3528-u-boot-rockchip.bin': No such file or directory
#   ERROR: target/linux failed to build.
#
# 根因：上游 2026-12-15 merge 给 package/boot/uboot-rockchip/Makefile 加了
# luckfox 板支持，并顺手把 Build/InstallDev 改成两段判断：
#     ifneq ($(UBOOT_IMAGE),)
#       $(foreach img,$(UBOOT_IMAGE), $(CP) $(PKG_BUILD_DIR)/$(img) ...)
#     else ifneq ($(TPL),)
#       $(CP) $(PKG_BUILD_DIR)/u-boot-rockchip.bin ...   ← e20c 本应走这里
# 但 include/u-boot.mk 的 U-Boot/Init 在每个 variant eval 时都会重置：
#     UBOOT_IMAGE:=u-boot.bin
# radxa-e20c-rk3528 与 rk3528/Default 都不覆盖它 → UBOOT_IMAGE 恒为
# "u-boot.bin"（非空）→ 第一分支永远为真 → 永远不会复制 u-boot-rockchip.bin
# → staging_dir/image 里没有这个文件 → dd 失败。
# 全文件只有 luckfox-pico-mini-b-rv1103 一处真正设置了 UBOOT_IMAGE。
#
# 修复：把判断改成只对「含 u-boot.bin 之外镜像」的板子走多镜像分支：
#     ifneq ($(filter-out u-boot.bin,$(UBOOT_IMAGE)),)
#   luckfox（4 个镜像）→ filter-out 后剩 3 个 → 仍走第一分支，不受影响
#   e20c（只有默认 u-boot.bin）→ filter-out 后为空 → 落 else ifneq TPL →
#   正常复制 u-boot-rockchip.bin
#
# 幂等：grep 原样，改过就跳过；上游修好后这里自动 no-op。
# 只影响 package/boot/uboot-rockchip 这一个包的 InstallDev 判断，其它平台
# （uboot-mediatek 等）没有这个分支，完全不受影响。
# =================================================================
UBOOT_RK_MK="$PKG_PATH/boot/uboot-rockchip/Makefile"
if [ -f "$UBOOT_RK_MK" ]; then
	if grep -qF 'ifneq ($(UBOOT_IMAGE),)' "$UBOOT_RK_MK"; then
		sed -i 's|ifneq ($(UBOOT_IMAGE),)|ifneq ($(filter-out u-boot.bin,$(UBOOT_IMAGE)),)|' "$UBOOT_RK_MK"
		echo "uboot-rockchip: patched InstallDev UBOOT_IMAGE check"
	fi
fi

# =================================================================
# EasyTier 版本对齐：上游 luci-app-easytier 的 version.mk 仍写 2.7.0，
# 但 EasyTier 2.7.2 已发布（插件仓库未 bump）。
#
# 关键坑：三个 Makefile 里的
#   -include $(dir $(lastword $(MAKEFILE_LIST)))../version.mk
# 在 OpenWrt 里是**失效**的：include $(TOPDIR)/rules.mk 之后
# MAKEFILE_LIST 的 lastword 已经变成 rules.mk 引入的某个 include/*.mk，
# $(dir ...)/../version.mk 指向 $(TOPDIR)/version.mk（不存在），-include 静默忽略，
# EASYTIER_VERSION 为空 → PKG_VERSION 退回兜底 2.7.0
# （所以只改 version.mk 时包版本始终 2.7.0，日志里 sed 明明成功了）。
# 这里：改 version.mk 的值 + 把三个 Makefile 的 include 改成绝对路径。
# 幂等：已是 2.7.2 且 include 已修则跳过。
# =================================================================
ET_VERSION_MK="$PKG_PATH/luci-app-easytier/version.mk"
if [ -f "$ET_VERSION_MK" ]; then
	if grep -qE '^EASYTIER_VERSION=2\.7\.2[[:space:]]*$' "$ET_VERSION_MK"; then
		echo "easytier: version.mk already 2.7.2"
	else
		sed -i -E 's/^EASYTIER_VERSION=.*/EASYTIER_VERSION=2.7.2/' "$ET_VERSION_MK"
		echo "easytier: version.mk -> $(grep -E '^EASYTIER_VERSION=' "$ET_VERSION_MK")"
	fi
	for et_mk in "$PKG_PATH/luci-app-easytier/easytier/Makefile" \
	             "$PKG_PATH/luci-app-easytier/easytier-noweb/Makefile" \
	             "$PKG_PATH/luci-app-easytier/luci-app-easytier/Makefile"; do
		[ -f "$et_mk" ] || continue
		if grep -qF 'lastword $(MAKEFILE_LIST)' "$et_mk"; then
			sed -i 's|-include $(dir $(lastword $(MAKEFILE_LIST)))../version.mk|-include $(TOPDIR)/package/luci-app-easytier/version.mk|' "$et_mk"
			echo "easytier: fixed version.mk include in $(basename "$(dirname "$et_mk")")/Makefile"
		fi
	done
fi

# =================================================================
# 修复 pon_userspace 里 Rust 包的过时 include 路径
# =================================================================
# 上游 immortalwrt/packages 的 3a9f8b5（"rust: remove the Rust toolchain"）
# 删掉了 feeds/packages/lang/rust —— 因为 openwrt 429ccec264
# （"tools/rust: add Rust host compiler"）把 Rust 工具链搬进了 build system，
# rust-package.mk / rust-values.mk 现在在 build system 的 include/ 下。
# 但 pbs05/openwrt-pon-userspace 的两个包仍写旧路径（各自 Makefile:16）：
#   airoha-pon-daemons、airoha-ponctl
#     include $(TOPDIR)/feeds/packages/lang/rust/rust-package.mk
# AIROHA-ALL 编到这里就挂：
#   Makefile:16: .../feeds/packages/lang/rust/rust-package.mk: No such file or directory
#   make[3]: *** No rule to make target ...  Stop.
#   ERROR: package/feeds/pon_userspace/airoha-pon-daemons failed to build.
# 新的 include/rust-package.mk 提供同名宏（RustBinPackage / Build/Compile/Cargo），
# 它 include 的 include/rust-values.mk 也仍提供 RUST_ARCH_DEPENDS，改路径即可。
# 同时清掉 PKG_BUILD_DEPENDS:=rust/host —— 该包已不存在（rust-package.mk 自己会
# 加 libstd-rust 依赖，tools/rust 作为 host tool 本就先于包编译）。
# 幂等：只有还写着旧路径的文件才会被改；上游改好后这里自动 no-op。
for PON_RUST_MK in $(grep -rlF 'feeds/packages/lang/rust/rust-package.mk' \
		"$FEEDS_DIR" "$PKG_PATH" 2>/dev/null); do
	sed -i 's|\$(TOPDIR)/feeds/packages/lang/rust/rust-package\.mk|$(INCLUDE_DIR)/rust-package.mk|' "$PON_RUST_MK"
	sed -i '/^PKG_BUILD_DEPENDS:=rust\/host[[:space:]]*$/d' "$PON_RUST_MK"
	echo "rust pkg include: patched ${PON_RUST_MK#$WRT_DIR/}"
done

# 新版 include/rust-package.mk 走 cargo 离线模式：
#     CARGO_PKG_ARGS = $(if $(PKG_SKIP_DOWNLOAD),,--offline)
# 上游的设计是「每个包自带 vendor tarball + .cargo/config.toml 指向 vendor/」。
# 但 pon_userspace 这两个包是旧式写法：源码就在 feed 目录里（PKG_URL 是 tree
# URL、无 PKG_SOURCE），没有 vendor 目录，offline 下解析依赖直接失败：
#     Installing airoha-pon-daemons v0.3.0 (...)
#     error: no matching package named `aes` found
#     location searched: crates.io index
#     note: offline mode (via `--offline`) can sometimes cause surprising failures
#     make[3]: *** [Makefile:49: .../airoha-pon-daemons-0.3.0/.built] Error 101
# 让 PKG_SKIP_DOWNLOAD 非空即可去掉 --offline（CARGO_PKG_ARGS 是递归展开变量，
# 在使用时才求值，所以写在 include 之后也生效；download.mk 早在 include
# package.mk 时就按空值评估过了，这里不会改变下载行为）。cargo 于是联网解析
# crates.io，Cargo.lock 又在（--locked 仍生效），版本仍是锁定的。
# 只扫 pon_userspace：feeds/packages 里的 Rust 包本来带 vendor，不能动。
# 幂等：已有 PKG_SKIP_DOWNLOAD 定义就跳过。
#
# ★ 必须插在 include rust-package.mk 之后、$(eval $(call BuildPackage,...)) 之前，
#   不能追加到文件末尾。OpenWrt 的 BuildPackage 是 $(eval $(call ...))，eval 阶段就
#   把 $(call Build/Compile) 展开成静态文本（--offline 在那时被固定下来），所以
#   末尾赋值来不及。实测（o41，最小 Makefile）：
#       SKIP:=1 在 eval 之后 → cargo --offline     ❌
#       SKIP:=1 在 eval 之前 → cargo               ✅
for PON_RUST_MK in $(grep -rlE '^[[:space:]]*include.*rust-package\.mk' \
		"$FEEDS_DIR/pon_userspace" 2>/dev/null); do
	if ! grep -q '^PKG_SKIP_DOWNLOAD' "$PON_RUST_MK"; then
		sed -i '/^[[:space:]]*include.*rust-package\.mk/a PKG_SKIP_DOWNLOAD:=1' "$PON_RUST_MK"
		echo "rust pkg offline: PKG_SKIP_DOWNLOAD set in ${PON_RUST_MK#$WRT_DIR/}"
	fi
	# 依赖变量也得换新名字：include/rust-values.mk 里
	#   RUST_ARCH_DEPENDS  = 只有架构约束
	#   RUST_PKG_DEPENDS   = RUST_ARCH_DEPENDS + 动态链接时的 +USE_RUST_TOOLCHAIN:libstd-rust
	# 新方案（CONFIG_USE_RUST_TOOLCHAIN + RUST_PREFER_DYNAMIC 默认 y）下 Rust 包
	# 链接共享 libstd，打包时会做库依赖检查，旧写法会失败：
	#   Package airoha-pond is missing dependencies for the following libraries:
	#   libstd-0b4029917f56506742ce425bd771bfd52d1f2ce798c25b1e755803e0adcbcfc7.so
	#   make[3]: *** [Makefile:60: .../airoha-pond-0.3.0-r5.apk] Error 1
	# 上游其他 Rust 包（如 feeds/packages 的 shadowsocks-rust）都用 $(RUST_PKG_DEPENDS)。
	sed -i 's|\$(RUST_ARCH_DEPENDS)|$(RUST_PKG_DEPENDS)|' "$PON_RUST_MK"
done
