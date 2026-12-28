#!/bin/sh
# Usage for Mac. Run with /bin/sh or pipe the complete file to sh.
# Usage: sh install.sh [--dir PATH] [--version vX.Y.Z] [--no-launch]
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
unset CDPATH

message() {
    case "$language" in
        zh*) printf '%s\n' "$2" ;;
        *)   printf '%s\n' "$1" ;;
    esac
}

fail() {
    message "Usage: $1" "Usage: $2" >&2
    exit 1
}

exists() { [ -e "$1" ] || [ -L "$1" ]; }
property() { plutil -extract "$2" raw -o - "$1/Contents/Info.plist"; }

is_usage() {
    [ -d "$1" ] && [ ! -L "$1" ] &&
        [ ! -L "$1/Contents" ] && [ ! -L "$1/Contents/Info.plist" ] &&
        [ "$(property "$1" CFBundleIdentifier)" = com.tyreal.codex-usage.mac ] &&
        [ "$(property "$1" CFBundleExecutable)" = UsageMac ] &&
        [ -x "$1/Contents/MacOS/UsageMac" ] && [ ! -L "$1/Contents/MacOS/UsageMac" ]
}

verify() {
    is_usage "$1" && [ -x "$1/Contents/Resources/helper/usage-helper" ] &&
        codesign --verify --deep --strict "$1"
}

download() {
    curl -qfsSL --proto '=https' --proto-redir '=https' --retry 2 \
        --connect-timeout 15 --max-time 180 -o "$stage/$1" "$base/$1" ||
        fail "Download failed: $1" "下载失败：$1"
}

cleanup() {
    status=$?
    trap - 0 HUP INT TERM
    # The previous bundle stays on the same volume until verification succeeds.
    if [ "$committed" != yes ] && exists "$stage/previous.app"; then
        if exists "$target" || ! mv "$stage/previous.app" "$target"; then
            message "Previous copy kept at $stage/previous.app" "旧版保留在 $stage/previous.app" >&2
            keep=yes
        fi
    fi
    if [ "$locked" = yes ]; then rmdir "$lock" || :; fi
    if [ "$keep" = no ]; then rm -rf "$stage"; fi
    exit "$status"
}

main() {
    language=${LC_ALL:-${LC_MESSAGES:-${LANG:-en}}}
    dir=''
    tag=''
    launch=yes
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --dir|--version)
                [ "$#" -ge 2 ] && [ -n "$2" ] || fail "Missing value for $1" "$1 缺少参数"
                case "$1" in
                    --dir) dir=$2 ;;
                    --version) tag=$2 ;;
                esac
                shift ;;
            --no-launch) launch=no ;;
            -h|--help)
                printf '%s\n' 'Usage: sh install.sh [--dir /absolute/path] [--version vX.Y.Z] [--no-launch]'
                return 0 ;;
            *) fail "Unknown option: $1" "未知选项：$1" ;;
        esac
        shift
    done

    [ "$(uname -s)" = Darwin ] || fail "Requires macOS 14.4 or later." "需要 macOS 14.4 或更高版本。"
    [ "$(id -u)" != 0 ] || fail "Run as your own user, without sudo." "请用普通用户运行，无需 sudo。"
    if [ "$(uname -m)" != arm64 ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null || :)" != 1 ]; then
        fail "Requires an Apple silicon Mac." "需要 Apple 芯片的 Mac。"
    fi
    os=$(SYSTEM_VERSION_COMPAT=0 sw_vers -productVersion)
    printf '%s\n' "$os" | awk -F. '($1+0 > 14 || ($1+0 == 14 && $2+0 >= 4)) { ok=1 } END { exit !ok }' ||
        fail "Requires macOS 14.4 or later (found $os)." "需要 macOS 14.4 或更高版本，当前为 ${os}。"

    base=https://github.com/Tyreal-Izual/MultiAgent-Usage/releases
    asset=Usage-macOS-arm64.zip
    if [ -n "$tag" ]; then
        case "$tag" in *[!v0-9.]*) fail "Use --version vX.Y.Z" "版本号格式为 vX.Y.Z" ;; esac
        printf '%s\n' "$tag" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$' ||
            fail "Use --version vX.Y.Z" "版本号格式为 vX.Y.Z"
        base="$base/download/$tag"
    else
        base="$base/latest/download"
    fi

    if [ -z "$dir" ]; then
        dir=/Applications
        if ! exists "$dir/Usage.app" && { exists "$HOME/Applications/Usage.app" || [ ! -w "$dir" ]; }; then
            dir="$HOME/Applications"
        fi
    fi
    case "$dir" in /*) ;; *) fail "Use an absolute directory path." "请使用绝对路径。" ;; esac
    mkdir -p "$dir"
    dir=$(cd -P "$dir" && pwd -P)
    target="$dir/Usage.app"
    if exists "$target" && ! is_usage "$target"; then
        fail "Refusing to replace an unrelated app or link at $target" "目标为其他应用或链接，已停止：$target"
    fi
    [ -w "$dir" ] || fail "Cannot write to $dir" "没有写入权限：$dir"
    stage=$(mktemp -d "$dir/.usage-install.XXXXXXXX")
    lock="$dir/.usage-install.lock"
    locked=no
    committed=no
    keep=no
    trap cleanup 0
    trap 'exit 1' HUP INT TERM

    message 'Downloading Usage for Mac…' '正在下载 Usage for Mac…'
    download "$asset.sha256"
    download "$asset"
    actual=$(cd "$stage" && shasum -a 256 "$asset")
    # Compare the entire line, including the fixed basename. Never interpret a
    # downloaded checksum file as a list of arbitrary paths.
    [ "$actual" = "$(cat "$stage/$asset.sha256")" ] ||
        fail "SHA-256 mismatch. Retry the installation." "SHA-256 校验不匹配，请重新运行安装命令。"
    message 'SHA-256 verified. Checking the app…' 'SHA-256 校验通过，正在检查应用…'
    zipinfo -1 "$stage/$asset" > "$stage/entries"
    if grep -Eqv '^Usage\.app/' "$stage/entries" || grep -Eq '(^|/)\.\.(/|$)' "$stage/entries"; then
        fail "Unexpected archive layout." "安装包目录结构异常。"
    fi
    ditto -x -k "$stage/$asset" "$stage/unpacked"
    app="$stage/unpacked/Usage.app"
    verify "$app" || fail "Invalid app identity or signature." "应用标识或签名校验失败。"
    version=$(property "$app" CFBundleShortVersionString)
    build=$(property "$app" CFBundleVersion)
    if [ -n "$tag" ] && [ "$tag" != "v$version" ]; then
        fail "Version mismatch." "安装包版本号不匹配。"
    fi

    mkdir "$lock" 2>/dev/null || fail "Install lock in use: $lock" "安装锁已被占用：$lock"
    locked=yes
    if exists "$target"; then
        is_usage "$target" || fail "Destination changed. Stopping." "目标已变化，停止安装。"
        if cmp -s "$target/Contents/MacOS/UsageMac" "$app/Contents/MacOS/UsageMac" &&
           cmp -s "$target/Contents/_CodeSignature/CodeResources" "$app/Contents/_CodeSignature/CodeResources" &&
           verify "$target" >/dev/null 2>&1; then
            committed=yes
        else
            if lsof -t "$target/Contents/MacOS/UsageMac" >/dev/null 2>&1; then
                fail "Quit Usage with ⌘Q, then run the same command again." "请按 ⌘Q 退出 Usage 后重新运行同一条命令。"
            fi
            mv "$target" "$stage/previous.app"
        fi
    fi
    if [ "$committed" = no ]; then
        mv "$app" "$target"
        if ! verify "$target"; then
            mv "$target" "$stage/rejected.app"
            fail "Installed app failed verification." "安装后校验失败。"
        fi
        committed=yes
    fi
    message "Usage $version (Build $build) is ready at $target" "Usage ${version}（构建 ${build}）已就绪：$target"
    if [ "$launch" = yes ]; then
        if ! open "$target"; then
            open -R "$target" || :
            fail "Installed. Open $target manually." "已安装，请手动打开 ${target}。"
        fi
    fi
}

# Keep the entry point last so a truncated download cannot start installation.
main "$@"
