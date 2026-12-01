# NotchBattery

沿着 MacBook 刘海外沿画一条带辉光的细线显示电量。鼠标靠近刘海时渐显，离开时渐隐，平时不占任何菜单栏空间。

A thin glowing line that traces the MacBook notch to show battery level. Appears only when the cursor approaches the notch.

## 效果

- 满电时线从刘海左上沿左边、底边、右边绕满一圈；电量越低线越短
- 颜色：低电量模式 → 黄；电量 < 20% → 红；其余 → 绿
- 充电时，线还没走到的那段路径上会有带辉光的小点，从末端流向线头；接着电源但没在充电（如充电器功率不够）时，小点更慢、更暗
- 高性能模式时辉光慢速闪烁
- 线条完全隐藏时停止绘制，动画不占资源
- 线条形状（底部连续圆角、两端沿屏幕圆角外弯）按 16 寸 MacBook Pro 实拍测量，按刘海高度等比例适配其他缩放和机型
- 电量变化由系统通知驱动，不轮询，几乎不耗电

## 安装

要求：带刘海的 Mac，macOS 12 及以上。

1. 从 [Releases](../../releases) 下载 `NotchBattery.zip`，解压后把 `NotchBattery.app` 拖进「应用程序」
2. 第一次打开会被系统拦下（未经 Apple 公证）。到「系统设置 → 隐私与安全性」，在底部点「仍要打开」；或在终端运行：
   ```bash
   xattr -dr com.apple.quarantine /Applications/NotchBattery.app
   ```
3. 开机自启：「系统设置 → 通用 → 登录项」，在「登录时打开」里点 + 选 NotchBattery

## 使用

没有菜单栏图标，app 本身就是开关：

- **打开**：双击 app（或 ⌘ 空格 搜索打开）。启动后线条会先亮 1.5 秒，表示已经开了
- **退出**：运行中再双击一次（或再从聚焦搜索打开一次）

## 从源码编译

```bash
./build.sh
```

需要 Xcode 命令行工具（`xcode-select --install`）。生成 `NotchBattery.app` 并复制到 `~/Applications`。

线宽、辉光、圆角、渐显时长等参数都在 `main.swift` 顶部，改完重新编译即可。调试参数：`--level 50` 固定显示 50%，`--charging` 模拟充电，`--plugged` 模拟接电但没充，`--lowpower` / `--highpower` 模拟能耗模式。
