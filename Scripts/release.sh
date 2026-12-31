#!/bin/bash
# Local staging only. No network publishing, tag, login item, or system settings.
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)"
out="dist/$version"
zip="ChargeCare-universal.zip"
./Scripts/check.sh
./Scripts/source.sh
(
    cd "$out"
    shasum -a 256 -c "$zip.sha256" ChargeCare-source.zip.sha256
    # A public download should contain exactly one app, without user data or other executables.
    diff -u <(LC_ALL=C sort <<'FILES'
ChargeCare.app/Contents/Info.plist
ChargeCare.app/Contents/MacOS/ChargeCare
ChargeCare.app/Contents/Resources/ChargeCare.icns
ChargeCare.app/Contents/Resources/LICENSE
ChargeCare.app/Contents/_CodeSignature/CodeResources
FILES
    ) <(unzip -Z1 "$zip" | grep -v '/$' | LC_ALL=C sort)
    test "$(plutil -extract CFBundleShortVersionString raw -o - ChargeCare.app/Contents/Info.plist)" = "$version"
    test "$(plutil -extract CFBundleIdentifier raw -o - ChargeCare.app/Contents/Info.plist)" = 'app.chargecare.menu'
)
checksum="$(awk 'NR == 1 { print $1 }' "$out/$zip.sha256")"
# Separate copy for the Releases editor. Only the ZIP and its checksum are download assets.
cat > "$out/Release.md" <<NOTES
# ChargeCare v$version · macOS 菜单栏充电养护

在菜单栏查看电量、温度与电池健康。打开面板即可分别查看上限进度、接线、供电来源和电池充电状态。

## 充电状态

- 达到上限后，面板可以同时显示「已充至 80% 上限」和「已接电 · 外部供电 · 未充电」。
- 从 80% 调到 85% 时，系统可能先显示「正在充电至 85% 上限」。电池读数尚未更新时标注「尚未报告充电」，调回后若仍报告充电也会注明。无法确认接线或供电时显示未知。
- 修复充电时系统省略满电字段导致读数丢失的问题。面板展开时，即使电量不变，电源通知也会触发复核。

在一台 M3 Pro MacBook Pro 上实测日常上限 80% → 85% → 80%。详见[演示与使用说明](https://github.com/Tsinghua9/ChargeCare/blob/v$version/README.md)和[验证记录](https://github.com/Tsinghua9/ChargeCare/blob/v$version/Docs/Verification.md)。

## 下载与安装

**下载**　在本页 Assets 选择 \`$zip\`。解压后把 \`ChargeCare.app\` 拖入「应用程序」并打开，点击菜单栏叶片。无需自己编译。已有旧版的用户请先确认没有待恢复的充满任务，再退出旧版。

- macOS 14 或更高版本，包含 Apple 芯片与 Intel 两种架构。仅在一台 Apple 芯片 Mac 上验证，Intel 只完成构建检查。
- 首次使用默认只读。旧版的实验授权与恢复记录可能继续生效。可读项目因机型而异，四档与「这次充满」仅对适配且授权的配置开放。
- 接电时维持本次充满目标，拔电或取消后尝试恢复原上限。恢复流程仅经模拟验证，出门前请以系统读数为准。
- 这是临时签名的预览构建，未通过 Apple 公证。macOS 可能阻止打开。请核实来源，必要时从可信源码构建，保留系统安全设置。

**SHA-256**　\`$checksum\`
NOTES
printf 'Prepared locally: %s/{%s,%s.sha256,Release.md}\n' "$out" "$zip" "$zip"
