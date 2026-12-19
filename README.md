# NotchBattery

绕着 MacBook 刘海外沿画一条发光细线显示电量。鼠标移到刘海附近才显示，移开自动隐藏，不占菜单栏位置。

Shows battery level as a thin glowing line around the MacBook notch. Stays hidden until you move the cursor near it.

## 效果

- 满电时沿着刘海左、下、右三边画满，电量越低线越短
- 平时绿色，电量低于 20% 变红，开了低电量模式变黄
- 插着电时，线还没画到的那段上会有带光晕的小点往线头流：正在充电就亮、流得快；接着电但没在充（比如充电器功率不够）就暗、流得慢
- 高性能模式下外圈光晕会慢闪，不过依赖私有接口，不是所有机型都能识别
- 底部圆角和顶部外弯弧度是照着 16 寸 MacBook Pro 实拍量出来的，其他机型和缩放下按刘海高度等比适配
- 电量靠系统通知更新，线条藏起来后自动停掉动画和定时器，平时基本不耗电，只有显示时才每 5 秒查一次高性能模式

## 安装

需要带刘海的 Mac，系统 macOS 12 及以上。

1. 去 [最新版本](https://github.com/wangmingkun148/NotchBattery/releases/latest) 下载 `NotchBattery.zip`，解压后把 `NotchBattery.app` 拖进「应用程序」。如果之前装过，先退掉旧版再覆盖
2. 软件没做 Apple 公证，第一次打开会被系统拦住，去「系统设置 > 隐私与安全性」里点「仍要打开」就行
3. 想开机自启的话，在「系统设置 > 通用 > 登录项」的「登录时打开」里把 NotchBattery 加进去

## 使用

没有菜单栏图标，app 本身就是开关。双击或用 ⌘ 空格 搜索打开，线条会先亮 1.5 秒提示启动成功；运行中再打开一次就退出。

## 从源码编译

```bash
./build.sh
```

需要 macOS 和 Xcode 命令行工具（`xcode-select --install`）。脚本只编 Apple 芯片（arm64）版本，签名校验通过后再分别放到当前目录和 `~/Applications`，中途出错会自动回滚旧版。

线宽、光晕、圆角、淡入淡出时长这些参数都在 `main.swift` 最上面，想微调改完重编就行。调试可以直接传参：`--level 50` 固定电量，`--charging` 模拟充电，`--plugged` 模拟接着电但没在充，`--lowpower` 和 `--highpower` 用来模拟低电量或高性能模式。
