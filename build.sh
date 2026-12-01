#!/bin/zsh
# 编译并打包成 NotchBattery.app（不在 Dock 显示）
set -e -o pipefail
cd "${0:A:h}"

if [[ $(uname -s) != Darwin ]]; then
    print -u2 "NotchBattery requires macOS and the Xcode command line tools."
    exit 1
fi

app=NotchBattery.app
checkout_app="$PWD/$app"
applications_dir=~/Applications
installed_app="$applications_dir/$app"
build_stage=
install_stage=
publishing=0

# 暂存目录与各自的目标在同一文件系统上，替换时只需移动目录。
replace_app() {
    local staging=$1 destination=$2
    if [[ -e "$destination" || -L "$destination" ]]; then
        mv "$destination" "$staging/previous.app" || return 1
    fi
    mv "$staging/$app" "$destination"
}

restore_app() {
    local staging=$1 destination=$2
    if [[ ! -e "$staging/$app" ]]; then
        mv "$destination" "$staging/$app" || return 1
    fi
    if [[ -e "$staging/previous.app" || -L "$staging/previous.app" ]]; then
        mv "$staging/previous.app" "$destination" || return 1
    fi
}

finish() {
    local result=$?
    trap - EXIT
    trap '' HUP INT TERM
    if (( publishing )); then
        if ! restore_app "$install_stage" "$installed_app"; then
            print -u2 "Installation rollback failed. Recovery files: $install_stage"
            install_stage=
        fi
        if ! restore_app "$build_stage" "$checkout_app"; then
            print -u2 "Build rollback failed. Recovery files: $build_stage"
            build_stage=
        fi
    fi
    if [[ -n "$install_stage" ]]; then
        rm -rf -- "$install_stage" || result=1
    fi
    if [[ -n "$build_stage" ]]; then
        rm -rf -- "$build_stage" || result=1
    fi
    exit "$result"
}

trap finish EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

build_stage=$(mktemp -d "$PWD/.notchbattery-build.XXXXXXXX")
bundle="$build_stage/$app"
binary="$bundle/Contents/MacOS/NotchBattery"
plist="$bundle/Contents/Info.plist"
mkdir -p "$bundle/Contents/MacOS"
cat > "$plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.notchbattery</string>
  <key>CFBundleName</key><string>NotchBattery</string>
  <key>CFBundleExecutable</key><string>NotchBattery</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
</dict></plist>
EOF
minimum_macos=$(plutil -extract LSMinimumSystemVersion raw -o - "$plist")
for arch in arm64 x86_64; do
    xcrun --sdk macosx swiftc -O -target "$arch-apple-macosx$minimum_macos" main.swift -o "$build_stage/$arch"
done
xcrun lipo -create -output "$binary" "$build_stage/arm64" "$build_stage/x86_64"
# 新版 lipo 的 -verify_arch 一次只接受一个架构，逐个校验以兼容新旧 Xcode
for arch in arm64 x86_64; do
    xcrun lipo "$binary" -verify_arch "$arch"
done
for arch in arm64 x86_64; do
    if ! xcrun vtool -arch "$arch" -show-build "$binary" |
        awk -v minimum="$minimum_macos" '$1 == "minos" && ($2 == minimum || $2 == minimum ".0") { supported = 1 }
                                         END { exit !supported }'; then
        print -u2 "Unexpected macOS deployment target in $arch binary (expected $minimum_macos)."
        exit 1
    fi
done
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"

mkdir -p "$applications_dir"
install_stage=$(mktemp -d "$applications_dir/.notchbattery-install.XXXXXXXX")
ditto "$bundle" "$install_stage/$app"
codesign --verify --strict "$install_stage/$app"

# 串行替换，避免同一用户同时运行两个构建脚本时互相覆盖备份。
zmodload zsh/system
lock_file="$applications_dir/.notchbattery-build.lock"
touch "$lock_file"
if ! zsystem flock -t 10 "$lock_file"; then
    print -u2 "Another NotchBattery build is publishing. Try again once it finishes."
    exit 1
fi
publishing=1
replace_app "$build_stage" "$checkout_app" || exit $?
replace_app "$install_stage" "$installed_app" || exit $?
publishing=0
print -r -- "built $checkout_app -> $installed_app"
