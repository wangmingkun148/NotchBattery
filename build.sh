#!/bin/zsh
# 编译打包 NotchBattery.app（不在 Dock 显示）
set -e -o pipefail
cd "${0:A:h}"

if [[ $(uname -s) != Darwin ]]; then
    print -u2 "macOS only (requires Xcode Command Line Tools)."
    exit 1
fi

app=NotchBattery.app
checkout_app="$PWD/$app"
applications_dir=~/Applications
installed_app="$applications_dir/$app"
build_stage=
install_stage=
publishing=0

# 临时目录建在目标同级目录下，同一文件系统内可以直接 mv 替换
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
            print -u2 "failed to roll back $installed_app; backup left in $install_stage"
            install_stage=
        fi
        if ! restore_app "$build_stage" "$checkout_app"; then
            print -u2 "failed to roll back $checkout_app; backup left in $build_stage"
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
xcrun lipo "$binary" -verify_arch arm64 x86_64
for arch in arm64 x86_64; do
    if ! xcrun vtool -arch "$arch" -show-build "$binary" |
        awk -v minimum="$minimum_macos" '$1 == "minos" && ($2 == minimum || $2 == minimum ".0") { supported = 1 }
                                         END { exit !supported }'; then
        print -u2 "$arch binary minos mismatch (expected $minimum_macos)"
        exit 1
    fi
done
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"

mkdir -p "$applications_dir"
install_stage=$(mktemp -d "$applications_dir/.notchbattery-install.XXXXXXXX")
ditto "$bundle" "$install_stage/$app"
codesign --verify --strict "$install_stage/$app"

# 加锁避免同时跑两个 build.sh 时互相覆盖
zmodload zsh/system
lock_file="$applications_dir/.notchbattery-build.lock"
touch "$lock_file"
if ! zsystem flock -t 10 "$lock_file"; then
    print -u2 "another build is updating $app, try again in a moment"
    exit 1
fi
publishing=1
replace_app "$build_stage" "$checkout_app" || exit $?
replace_app "$install_stage" "$installed_app" || exit $?
publishing=0
print -r -- "built $checkout_app -> $installed_app"
