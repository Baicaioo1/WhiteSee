#!/bin/zsh -f
# All home-directory operations run as the logged-in user, including from Installer.
emulate -LR zsh
set -eu
umask 077
phase=$1
apps=${2:A}
profile=${3:A}
expected_build=$4
canonical="$apps/WhiteSee.app"
identifier=local.baicai.yinglan
lsreg=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
die() { print -u2 -r -- "WhiteSee: $*"; exit 1; }
[[ $EUID != 0 ]] || die '个人目录迁移必须以普通用户运行。'
[[ "$phase" = preinstall || "$phase" = postinstall ]] || exit 2

value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null; }
check_copy() {
    local app="$1" build exe
    [[ ! -L "$app" && -d "$app" && "$(value "$app" CFBundleIdentifier)" = "$identifier" ]] || die "文件名称冲突：$app"
    build=$(value "$app" CFBundleVersion)
    [[ "$build" = <-> && "$expected_build" = <-> ]] || die "无法核对版本：$app"
    (( build <= expected_build )) || die "已安装的版本较新：$app"
    exe=$(value "$app" CFBundleExecutable)
    [[ "$exe" = WhiteSee || "$exe" = Yinglan || "$exe" = 映览 ]] || die "无法核对程序：$app"
    local pids status_code=0
    pids=$(/usr/sbin/lsof -t "$app/Contents/MacOS/$exe") || status_code=$?
    [[ $status_code = 1 && -z "$pids" ]] || die "请先退出 $app，再运行安装器。"
}
if [[ -e "$canonical" || -L "$canonical" ]]; then check_copy "$canonical"; fi
if [[ "$phase" = postinstall ]]; then
    [[ "$(value "$canonical" CFBundleVersion)" = "$expected_build" ]] || die '新版尚未就位。'
    /usr/bin/codesign --verify --strict "$canonical" || die '新版签名校验失败。'
fi

typeset -a copies
typeset -A retired
desktop="$profile/Desktop/WhiteSee.app"
old_desktop="$profile/Desktop/映览.app"
repair_desktop=0
for root in "$apps" "$profile/Applications" "$profile/Desktop"; do
    [[ -d "$root" && ! -L "$root" ]] || continue
    for candidate in "$root"/{WhiteSee*,映览*,.WhiteSee-backup-*,.映览-backup-*}.app(N); do
        [[ "$candidate" != "$canonical" && ! -L "$candidate" && -d "$candidate" ]] || continue
        [[ "$(value "$candidate" CFBundleIdentifier)" = "$identifier" ]] || continue
        check_copy "$candidate"
        [[ -w "$root" ]] || die "请由可管理此目录的用户升级：$root"
        copies+=("$candidate")
        retired[$candidate]=1
        [[ "$candidate" != "$desktop" && "$candidate" != "$old_desktop" ]] || repair_desktop=1
    done
done
[[ "$phase" = postinstall ]] || exit 0

# Remember old link targets before moving verified bundles. Do not touch other desktop entries.
typeset -a old_links
for link in "$desktop" "$old_desktop"; do
    if [[ -L "$link" ]]; then
        dest=${link:A}
        if [[ "$dest" = "$canonical" || -n "${retired[$dest]-}" || ( ! -e "$dest" && ( "$dest" = "$profile/Applications/WhiteSee.app" || "$dest" = "$profile/Applications/映览.app" ) ) ]]; then
            repair_desktop=1
            [[ "$dest" = "$canonical" && "$link" = "$desktop" ]] || old_links+=("$link")
        fi
    fi
done
for candidate in "${copies[@]}"; do
    backups="$profile/Library/Application Support/WhiteSee/升级备份"
    /bin/mkdir -p "$backups"
    work=$(/usr/bin/mktemp -d "$backups/升级-XXXXXX")
    name=${candidate:t}
    archive="$work/$name.zip"
    /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$candidate" "$archive"
    /usr/bin/ditto -x -k "$archive" "$work/check"
    /usr/bin/diff -qr "$candidate" "$work/check/$name" >/dev/null || die "备份校验未通过，原件已保留：$candidate"
    check_copy "$candidate"
    if [[ "$apps" = /Applications ]]; then "$lsreg" -u "$candidate" >/dev/null 2>&1 || true; fi
    /bin/mv "$candidate" "$work/retired.bundle"
    if ! /usr/bin/diff -qr "$work/retired.bundle" "$work/check/$name" > /dev/null; then
        /bin/mv "$work/retired.bundle" "$candidate"
        die "原件在升级时发生变化，已恢复：$candidate"
    fi
    /bin/rm -rf "$work/check" "$work/retired.bundle"
    print -r -- "已归档：$candidate → $archive"
done
for link in "${old_links[@]}"; do [[ ! -L "$link" ]] || /bin/rm "$link"; done
if (( repair_desktop )) && [[ ! -e "$desktop" && ! -L "$desktop" ]]; then /bin/ln -s "$canonical" "$desktop"; fi
if [[ "$apps" = /Applications ]]; then "$lsreg" -f "$canonical" >/dev/null; fi
