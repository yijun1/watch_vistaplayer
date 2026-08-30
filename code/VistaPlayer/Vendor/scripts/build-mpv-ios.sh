#!/usr/bin/env bash
#
# build-mpv-ios.sh — libmpv iOS 交叉编译管线（TECHNICAL_DESIGN §3.1）
#
# 依赖链（全部关 GPL，自底向上）：
#   FFmpeg(无 --enable-gpl, videotoolbox/network)
#   → freetype → fribidi → harfbuzz → libass(CoreText font provider)
#   → libplacebo → mpv(-Dgpl=false -Dcplayer=false -Dlibmpv=true)
#
# 产物：Vendor/xcframeworks/MPVBridge.xcframework（动态框架，device arm64 +
# simulator arm64 两个 slice），满足 LGPL v2.1 §6「可替换」要求。
# framework 与 clang 模块同名 MPVBridge（模块自动发现的硬性要求）。
#
# 前置工具：brew install meson ninja pkg-config（另需 Xcode 与 iOS SDK）。
#
# 用法：
#   ./build-mpv-ios.sh [选项]
#     --skip-deps        跳过依赖编译，仅重建 mpv 与 xcframework
#     --slice <name>     只编一个 slice：device | simulator（默认都编）
#     --clean            清理 build/ 与 dist/ 后全量重建
#     -j <N>             并行任务数（默认 CPU 核数）
#     -h, --help         显示帮助
#
# 注意：src/ build/ dist/ 为编译缓存，不进 git；仅 xcframeworks/ 产物归档。

set -euo pipefail

# ---------------------------------------------------------------- 版本集中管理

FFMPEG_VERSION="7.1"
FREETYPE_VERSION="2.13.3"
FRIBIDI_VERSION="1.0.16"
HARFBUZZ_VERSION="10.1.0"
LIBASS_VERSION="0.17.3"
LIBPLACEBO_VERSION="7.349.0"
# libplacebo 的 GitHub tarball 不含 git submodule（3rdparty/* 为空目录），
# 需单独补齐这两个 header-only 依赖（vulkan stubs 与 fast_float 无条件参与编译）。
VULKAN_HEADERS_VERSION="1.4.309"
FAST_FLOAT_VERSION="7.0.0"
MPV_VERSION="0.39.0"

IOS_DEPLOYMENT_TARGET="17.0"

# 注：ffmpeg.org 直连被重置、github.com 间歇性超时，改用官方 GitHub codeload
# 镜像（FFmpeg/FFmpeg tag n7.1，与 ffmpeg.org releases 同源）。
FFMPEG_URL="https://codeload.github.com/FFmpeg/FFmpeg/tar.gz/refs/tags/n${FFMPEG_VERSION}"
FREETYPE_URL="https://download.savannah.gnu.org/releases/freetype/freetype-${FREETYPE_VERSION}.tar.xz"
FRIBIDI_URL="https://github.com/fribidi/fribidi/releases/download/v${FRIBIDI_VERSION}/fribidi-${FRIBIDI_VERSION}.tar.xz"
HARFBUZZ_URL="https://github.com/harfbuzz/harfbuzz/releases/download/${HARFBUZZ_VERSION}/harfbuzz-${HARFBUZZ_VERSION}.tar.xz"
LIBASS_URL="https://github.com/libass/libass/releases/download/${LIBASS_VERSION}/libass-${LIBASS_VERSION}.tar.xz"
LIBPLACEBO_URL="https://codeload.github.com/haasn/libplacebo/tar.gz/refs/tags/v${LIBPLACEBO_VERSION}"
VULKAN_HEADERS_URL="https://codeload.github.com/KhronosGroup/Vulkan-Headers/tar.gz/refs/tags/v${VULKAN_HEADERS_VERSION}"
FAST_FLOAT_URL="https://codeload.github.com/fastfloat/fast_float/tar.gz/refs/tags/v${FAST_FLOAT_VERSION}"
MPV_URL="https://codeload.github.com/mpv-player/mpv/tar.gz/refs/tags/v${MPV_VERSION}"

# ---------------------------------------------------------------- 目录布局

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENDOR_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
SRC_DIR="${VENDOR_ROOT}/src"            # 源码包缓存
BUILD_DIR="${VENDOR_ROOT}/build"        # 编译中间产物
DIST_DIR="${VENDOR_ROOT}/dist"          # 各 slice 安装前缀
XCFRAMEWORKS_DIR="${VENDOR_ROOT}/xcframeworks"

# ---------------------------------------------------------------- 开关

SKIP_DEPS=0
CLEAN=0
SLICES=(device simulator)
JOBS="$(sysctl -n hw.ncpu)"

usage() {
    sed -n '2,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

log()  { printf '\033[1;34m[build-mpv]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[build-mpv] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --skip-deps) SKIP_DEPS=1 ;;
            --clean)     CLEAN=1 ;;
            --slice)
                [[ $# -ge 2 ]] || die "--slice 需要参数 device|simulator"
                case "$2" in
                    device|simulator) SLICES=("$2") ;;
                    *) die "未知 slice：$2" ;;
                esac
                shift
                ;;
            -j)
                [[ $# -ge 2 ]] || die "-j 需要并行数"
                JOBS="$2"
                shift
                ;;
            -h|--help) usage; exit 0 ;;
            *) die "未知参数：$1（-h 查看帮助）" ;;
        esac
        shift
    done
}

# ---------------------------------------------------------------- 环境检查

require_tools() {
    local missing=()
    for tool in meson ninja pkg-config curl tar xcodebuild xcrun clang; do
        command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
    done
    ((${#missing[@]} == 0)) || die "缺少工具：${missing[*]}（brew install meson ninja pkg-config）"
    xcrun --sdk iphoneos --show-sdk-version >/dev/null 2>&1 || die "未找到 iOS SDK"
}

# mpv 的 macos-sdk-version.py 等脚本经 `#!/usr/bin/env python3` 执行。
# 某些机器 PATH 里排第一的是损坏的 python3（如 /Library/Frameworks 下
# stdout 被静默丢弃的 3.14），meson run_command 会拿到空 stdout 而 setup 失败。
# 探测一个能正常输出的 python3，经 shim 目录置顶 PATH。
sanity_python() {
    local candidate path
    for candidate in python3 /opt/homebrew/bin/python3 /usr/bin/python3 /usr/local/bin/python3; do
        path="$(command -v "${candidate}" 2>/dev/null || true)"
        [[ -n "${path}" ]] || continue
        if [[ "$("${path}" -c 'print("ok")' 2>/dev/null)" == "ok" ]]; then
            mkdir -p "${BUILD_DIR}/shim"
            ln -sf "${path}" "${BUILD_DIR}/shim/python3"
            export PATH="${BUILD_DIR}/shim:${PATH}"
            log "python3 shim → ${path}"
            return 0
        fi
    done
    die "未找到可用的 python3（stdout 输出异常）"
}

sdk_for_slice() {
    case "$1" in
        device)    echo iphoneos ;;
        simulator) echo iphonesimulator ;;
        *) die "未知 slice：$1" ;;
    esac
}

min_version_flag_for_slice() {
    case "$1" in
        device)    echo "-miphoneos-version-min=${IOS_DEPLOYMENT_TARGET}" ;;
        simulator) echo "-mios-simulator-version-min=${IOS_DEPLOYMENT_TARGET}" ;;
        *) die "未知 slice：$1" ;;
    esac
}

prefix_for_slice() { echo "${DIST_DIR}/$1"; }

# ---------------------------------------------------------------- 源码获取

# fetch <url> <tarball 文件名> → 输出解压后的源码目录路径
fetch() {
    local url="$1" name="$2"
    local tarball="${SRC_DIR}/${name}"
    local marker="${tarball}.extracted"

    mkdir -p "${SRC_DIR}"
    if [[ ! -f "${tarball}" ]]; then
        log "下载 ${url}"
        # 失败时删除半截文件，避免下次误用损坏缓存；网络抖动环境加重试+断点续传。
        curl -fL --connect-timeout 20 --retry 5 --retry-all-errors -C - \
            -o "${tarball}" "${url}" || { rm -f "${tarball}"; die "下载失败：${url}"; }
    fi
    if [[ ! -d "${marker}" ]]; then
        local dest="${SRC_DIR}/extract/${name%.tar.*}"
        rm -rf "${dest}"
        mkdir -p "${dest}"
        tar -xf "${tarball}" -C "${dest}" --strip-components 1
        mkdir -p "${marker}"
        echo "${dest}" > "${marker}/path"
    fi
    cat "${marker}/path"
}

# fetch_into <url> <tarball 文件名> <目标目录> —— 解压到指定目录（补齐 submodule 用）
fetch_into() {
    local url="$1" name="$2" dest="$3"
    local tarball="${SRC_DIR}/${name}"
    mkdir -p "${SRC_DIR}"
    if [[ ! -f "${tarball}" ]]; then
        log "下载 ${url}"
        curl -fL --connect-timeout 20 --retry 5 --retry-all-errors -C - \
            -o "${tarball}" "${url}" || { rm -f "${tarball}"; die "下载失败：${url}"; }
    fi
    if [[ ! -f "${dest}/.populated" ]]; then
        rm -rf "${dest}"
        mkdir -p "${dest}"
        tar -xf "${tarball}" -C "${dest}" --strip-components 1
        touch "${dest}/.populated"
    fi
}

# ---------------------------------------------------------------- meson cross file

# write_cross_file <slice> <输出路径>
# 参考社区项目 mpv-ios / FFmpeg-iOS-build-script 的 cross file 写法（§3.1 风险缓冲）。
write_cross_file() {
    local slice="$1" out="$2"
    local sdk sysroot minflag
    sdk="$(sdk_for_slice "${slice}")"
    sysroot="$(xcrun --sdk "${sdk}" --show-sdk-path)"
    minflag="$(min_version_flag_for_slice "${slice}")"

    mkdir -p "$(dirname "${out}")"
    # 内容未变化时不重写，避免 mtime 变化触发 meson build 目录无谓 regen。
    local tmp="${out}.tmp"
    cat > "${tmp}" <<EOF
[host_machine]
system = 'darwin'
subsystem = 'ios'
kernel = 'xnu'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'

[binaries]
c = 'clang'
cpp = 'clang++'
objc = 'clang'
objcpp = 'clang++'
ar = 'ar'
strip = 'strip'
pkg-config = 'pkg-config'

[built-in options]
c_args = ['-arch', 'arm64', '-isysroot', '${sysroot}', '${minflag}']
cpp_args = ['-arch', 'arm64', '-isysroot', '${sysroot}', '${minflag}']
objc_args = ['-arch', 'arm64', '-isysroot', '${sysroot}', '${minflag}']
c_link_args = ['-arch', 'arm64', '-isysroot', '${sysroot}', '${minflag}']
cpp_link_args = ['-arch', 'arm64', '-isysroot', '${sysroot}', '${minflag}']
objc_link_args = ['-arch', 'arm64', '-isysroot', '${sysroot}', '${minflag}']

# 注意：不设置 [properties] sys_root —— meson 会把它前置到 pkg-config 返回的
# 绝对 -I/-L 路径上（变成 <sdk>/<prefix>/...），导致找不到头文件。
# clang 已通过 c_args 的 -isysroot 定位 SDK，无需 meson 再介入。
EOF
    if [[ -f "${out}" ]] && cmp -s "${tmp}" "${out}"; then
        rm -f "${tmp}"
    else
        mv "${tmp}" "${out}"
    fi
}

# meson_build <slice> <源码目录> <build 目录名> [meson 参数...]
meson_build() {
    local slice="$1" srcdir="$2" name="$3"
    shift 3
    local prefix crossfile builddir
    prefix="$(prefix_for_slice "${slice}")"
    crossfile="${BUILD_DIR}/cross/${slice}.cross"
    builddir="${BUILD_DIR}/${slice}/${name}"

    write_cross_file "${slice}" "${crossfile}"

    # 依赖可见性：meson 的 pkg-config 只查当前 slice 前缀。
    export PKG_CONFIG_PATH="${prefix}/lib/pkgconfig"
    export PKG_CONFIG_LIBDIR="${prefix}/lib/pkgconfig"

    if [[ ! -d "${builddir}" ]]; then
        log "[${slice}] meson setup ${name}"
        meson setup "${builddir}" "${srcdir}" \
            --cross-file "${crossfile}" \
            --prefix "${prefix}" \
            --buildtype release \
            --default-library static \
            "$@"
    fi
    log "[${slice}] 编译安装 ${name}"
    meson compile -C "${builddir}" -j "${JOBS}"
    meson install -C "${builddir}"
}

# ---------------------------------------------------------------- 各依赖构建

build_freetype() {
    local slice="$1"
    local srcdir
    srcdir="$(fetch "${FREETYPE_URL}" "freetype-${FREETYPE_VERSION}.tar.xz")"
    meson_build "${slice}" "${srcdir}" freetype \
        -Dzlib=enabled -Dpng=disabled -Dbrotli=disabled \
        -Dbzip2=disabled -Dharfbuzz=disabled
}

build_fribidi() {
    local slice="$1"
    local srcdir
    srcdir="$(fetch "${FRIBIDI_URL}" "fribidi-${FRIBIDI_VERSION}.tar.xz")"
    meson_build "${slice}" "${srcdir}" fribidi \
        -Dtests=false -Ddocs=false -Dbin=false
}

build_harfbuzz() {
    local slice="$1"
    local srcdir
    srcdir="$(fetch "${HARFBUZZ_URL}" "harfbuzz-${HARFBUZZ_VERSION}.tar.xz")"
    meson_build "${slice}" "${srcdir}" harfbuzz \
        -Dfreetype=enabled -Dglib=disabled -Dgobject=disabled \
        -Dicu=disabled -Dtests=disabled -Ddocs=disabled -Dutilities=disabled
}

build_libass() {
    local slice="$1"
    local srcdir
    srcdir="$(fetch "${LIBASS_URL}" "libass-${LIBASS_VERSION}.tar.xz")"
    # iOS 用 CoreText font provider 替代 fontconfig（§3.1）。
    meson_build "${slice}" "${srcdir}" libass \
        -Dfontconfig=disabled -Dcoretext=enabled -Ddirectwrite=disabled \
        -Dasm=disabled -Dtest=false
}

build_libplacebo() {
    local slice="$1"
    local srcdir
    srcdir="$(fetch "${LIBPLACEBO_URL}" "libplacebo-${LIBPLACEBO_VERSION}.tar.gz")"
    # 补齐 GitHub tarball 缺失的 git submodule（3rdparty 为空目录）。
    fetch_into "${VULKAN_HEADERS_URL}" "Vulkan-Headers-${VULKAN_HEADERS_VERSION}.tar.gz" \
        "${srcdir}/3rdparty/Vulkan-Headers"
    fetch_into "${FAST_FLOAT_URL}" "fast_float-${FAST_FLOAT_VERSION}.tar.gz" \
        "${srcdir}/3rdparty/fast_float"
    # iOS 仅需基础构建（§3.1）。注意：mpv 的 ios-gl 走自带的 OpenGL ES RA，
    # 不依赖 libplacebo 的 opengl 组件（mpv meson 仅校验 libplacebo 版本），
    # 故 opengl 也关掉，规避 libplacebo GL loader（glad/EGL）在 iOS 的检测问题。
    meson_build "${slice}" "${srcdir}" libplacebo \
        -Dvulkan=disabled -Dopengl=disabled -Dd3d11=disabled \
        -Dglslang=disabled -Dshaderc=disabled -Dlcms=disabled \
        -Ddemos=false -Dtests=false -Dbench=false
}

build_ffmpeg() {
    local slice="$1"
    local sdk sysroot minflag prefix srcdir builddir
    sdk="$(sdk_for_slice "${slice}")"
    sysroot="$(xcrun --sdk "${sdk}" --show-sdk-path)"
    minflag="$(min_version_flag_for_slice "${slice}")"
    prefix="$(prefix_for_slice "${slice}")"
    srcdir="$(fetch "${FFMPEG_URL}" "ffmpeg-${FFMPEG_VERSION}.tar.gz")"
    builddir="${BUILD_DIR}/${slice}/ffmpeg"

    mkdir -p "${builddir}"
    pushd "${builddir}" >/dev/null

    if [[ ! -f config.mak ]]; then
        log "[${slice}] configure FFmpeg ${FFMPEG_VERSION}"
        # LGPL 合规：不加 --enable-gpl，不含 x264 等 GPL 组件（§9）。
        # 启用 videotoolbox 硬解与 network（http/hls/rtsp 走协议/解复用默认集）。
        # --enable-securetransport：--disable-autodetect 会连带关掉全部 TLS
        # 后端，必须显式打开，否则 https/tls 协议虽在白名单内却无实现，
        # HLS-over-https 无法播放。
        # 保留调试符号（不加 --disable-debug）：供 dsymutil 生成 dSYM，
        # 符号在 make_framework 阶段从 framework 二进制中剥离，不随包分发。
        "${srcdir}/configure" \
            --prefix="${prefix}" \
            --target-os=darwin \
            --arch=aarch64 \
            --enable-cross-compile \
            --cc=clang \
            --extra-cflags="-arch arm64 -isysroot ${sysroot} ${minflag}" \
            --extra-ldflags="-arch arm64 -isysroot ${sysroot} ${minflag}" \
            --enable-static --disable-shared \
            --enable-pic \
            --disable-programs --disable-doc \
            --disable-autodetect \
            --enable-securetransport \
            --enable-videotoolbox --enable-audiotoolbox \
            --disable-indevs --disable-outdevs \
            --enable-network \
            --enable-protocol=http,https,tcp,tls,rtp,rtsp,hls,file \
            --pkg-config-flags=--static
    fi

    log "[${slice}] 编译安装 FFmpeg"
    make -j "${JOBS}"
    make install
    popd >/dev/null
}

build_mpv() {
    local slice="$1"
    local srcdir
    srcdir="$(fetch "${MPV_URL}" "mpv-${MPV_VERSION}.tar.gz")"

    local prefix crossfile builddir
    prefix="$(prefix_for_slice "${slice}")"
    crossfile="${BUILD_DIR}/cross/${slice}.cross"
    builddir="${BUILD_DIR}/${slice}/mpv"
    write_cross_file "${slice}" "${crossfile}"

    export PKG_CONFIG_PATH="${prefix}/lib/pkgconfig"
    export PKG_CONFIG_LIBDIR="${prefix}/lib/pkgconfig"

    if [[ ! -d "${builddir}" ]]; then
        log "[${slice}] meson setup mpv ${MPV_VERSION}"
        # §3.1：-Dgpl=false（LGPL 合规）-Dcplayer=false -Dlibmpv=true；
        # iOS GLES 渲染 + VideoToolbox 硬解；裁剪 cocoa/lua 等桌面组件。
        # gl=enabled + plain-gl=enabled：libmpv 的 OpenGL render API
        #（video/out/opengl/libmpv_gl.c）挂在 features['gl'] 下，而 ios-gl 只提供
        # hwdec interop、不置位 gl；plain-gl 无需窗口系统即可置位（EAGL 由 App 侧持有）。
        # buildtype=debugoptimized（-O2 -g）：保留 DWARF 供 dsymutil 提取 dSYM，
        # 符号在 make_framework 阶段剥离。
        meson setup "${builddir}" "${srcdir}" \
            --cross-file "${crossfile}" \
            --prefix "${prefix}" \
            --buildtype debugoptimized \
            --default-library shared \
            -Dgpl=false \
            -Dcplayer=false \
            -Dlibmpv=true \
            -Dios-gl=enabled \
            -Dvideotoolbox-gl=disabled \
            -Dgl=enabled \
            -Dplain-gl=enabled \
            -Dcocoa=disabled \
            -Davfoundation=disabled \
            -Dswift-build=disabled \
            -Dmacos-media-player=disabled \
            -Dlua=disabled \
            -Djavascript=disabled \
            -Duchardet=disabled \
            -Dtests=false
    fi
    log "[${slice}] 编译安装 mpv"
    meson compile -C "${builddir}" -j "${JOBS}"
    meson install -C "${builddir}"
}

# ---------------------------------------------------------------- 产物组装

# 把 dist/<slice> 下的 libmpv dylib + 头文件包装成标准动态 framework。
# 注意：framework 与模块同名（MPVBridge）——Clang 按「模块名.framework」做
# 自动发现，模块名与 framework 名不一致会导致 import MPVBridge 失败。
make_framework() {
    local slice="$1"
    local prefix fwdir dylib
    prefix="$(prefix_for_slice "${slice}")"
    fwdir="${BUILD_DIR}/framework/${slice}/MPVBridge.framework"

    dylib="$(find "${prefix}/lib" -maxdepth 1 -name 'libmpv*.dylib' | head -n 1)"
    [[ -n "${dylib}" ]] || die "[${slice}] 未找到 libmpv dylib（先执行 mpv 构建）"

    log "[${slice}] 组装 MPVBridge.framework"
    rm -rf "${fwdir}"
    mkdir -p "${fwdir}/Headers"

    cp "${dylib}" "${fwdir}/MPVBridge"
    install_name_tool -id "@rpath/MPVBridge.framework/MPVBridge" "${fwdir}/MPVBridge"

    # 先从带 DWARF 的二进制提取 dSYM（随 xcframework 归档，App Store 上传校验
    # 与线上崩溃符号化所需），再剥离二进制中的调试段。
    # strip -S 保留符号表（崩溃日志仍有函数名），仅去 DWARF。
    rm -rf "${fwdir}.dSYM"
    dsymutil "${fwdir}/MPVBridge" -o "${fwdir}.dSYM"
    strip -S "${fwdir}/MPVBridge"

    # mpv 公开头文件（client.h / render_gl.h / stream_cb.h 等）。
    cp "${prefix}"/include/mpv/*.h "${fwdir}/Headers/"

    # Swift 侧以 `import MPVBridge` 使用：umbrella header + module map（§3.1）。
    mkdir -p "${fwdir}/Modules"
    cat > "${fwdir}/Headers/MPVBridge.h" <<EOF
#ifndef MPV_BRIDGE_H
#define MPV_BRIDGE_H

#include "client.h"
#include "render.h"
#include "render_gl.h"
#include "stream_cb.h"

#endif /* MPV_BRIDGE_H */
EOF

    cat > "${fwdir}/Modules/module.modulemap" <<EOF
framework module MPVBridge {
    umbrella header "MPVBridge.h"
    export *
    module * { export * }
}
EOF

    cat > "${fwdir}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>io.mpv.libmpv</string>
    <key>CFBundleName</key><string>MPVBridge</string>
    <key>CFBundleExecutable</key><string>MPVBridge</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleVersion</key><string>${MPV_VERSION}</string>
    <key>CFBundleShortVersionString</key><string>${MPV_VERSION}</string>
    <key>MinimumOSVersion</key><string>${IOS_DEPLOYMENT_TARGET}</string>
</dict>
</plist>
EOF
}

create_xcframework() {
    local args=()
    local slice
    for slice in "${SLICES[@]}"; do
        # -debug-symbols：把对应 dSYM 一并打进 xcframework，
        # Xcode 归档时会自动收进 .xcarchive 的 dSYMs 目录。
        args+=(-framework "${BUILD_DIR}/framework/${slice}/MPVBridge.framework"
               -debug-symbols "${BUILD_DIR}/framework/${slice}/MPVBridge.framework.dSYM")
    done

    log "生成 MPVBridge.xcframework"
    mkdir -p "${XCFRAMEWORKS_DIR}"
    rm -rf "${XCFRAMEWORKS_DIR}/MPVBridge.xcframework"
    xcodebuild -create-xcframework "${args[@]}" \
        -output "${XCFRAMEWORKS_DIR}/MPVBridge.xcframework"
}

# ---------------------------------------------------------------- 主流程

main() {
    parse_args "$@"
    require_tools

    if [[ "${CLEAN}" -eq 1 ]]; then
        log "清理 ${BUILD_DIR} 与 ${DIST_DIR}"
        rm -rf "${BUILD_DIR}" "${DIST_DIR}"
    fi
    mkdir -p "${SRC_DIR}" "${BUILD_DIR}" "${DIST_DIR}"
    sanity_python

    local slice
    for slice in "${SLICES[@]}"; do
        log "===== slice: ${slice} ====="
        if [[ "${SKIP_DEPS}" -eq 0 ]]; then
            build_ffmpeg "${slice}"
            build_freetype "${slice}"
            build_fribidi "${slice}"
            build_harfbuzz "${slice}"
            build_libass "${slice}"
            build_libplacebo "${slice}"
        else
            log "--skip-deps：跳过依赖编译"
        fi
        build_mpv "${slice}"
        make_framework "${slice}"
    done

    create_xcframework

    log "完成：${XCFRAMEWORKS_DIR}/MPVBridge.xcframework"
    log "SPM 侧已由 Packages/MPVBridge（binaryTarget）接入，无需手动拖入工程。"
}

main "$@"
