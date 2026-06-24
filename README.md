# caps-cn-light

把 Caps Lock 指示灯变成中英文状态指示灯。中文亮，英文灭。

专为 macOS + 微信输入法（WeType）设计。适合把 Caps Lock 改成 Control 之后灯闲置的人。

## 安装

```bash
git clone https://github.com/你的用户名/caps-cn-light.git
cd caps-cn-light
bash install.sh
```

首次运行需要在系统设置里授权两个权限：**输入监听** 和 **辅助功能**。

## 工作原理

三层机制：

1. **输入法切换通知** — 切入 WeType 亮灯，切走灭灯
2. **Shift 镜像** — 监听单独 Shift 按键，跟踪 WeType 内部的中英文切换
3. **被动探测纠偏** — 切换后下一次打字时，通过 Accessibility API 验证真实状态

LED 通过 IOKit HID 直接控制物理灯，不影响 Caps Lock 键本身的功能。

## 文件

```
CapsCNLight.swift          主程序（单文件）
build.sh                   编译脚本
install.sh                 安装脚本（编译 + 开机自启）
com.user.caps-cn-light.plist   launchd 配置
```

## 常用命令

```bash
# 查看日志
tail -f ~/Library/Logs/CapsCNLight.log

# 重启服务
launchctl unload ~/Library/LaunchAgents/com.user.caps-cn-light.plist
launchctl load ~/Library/LaunchAgents/com.user.caps-cn-light.plist

# 卸载
launchctl unload ~/Library/LaunchAgents/com.user.caps-cn-light.plist
rm ~/Library/LaunchAgents/com.user.caps-cn-light.plist
rm -rf ~/Applications/CapsCNLight.app
```

## 局限

- 仅支持微信输入法（WeType），需要修改 `weTypeID` 才能适配其他输入法
- WeType 不暴露中英状态给外部程序，所以依赖 Shift 镜像 + 被动验证
- 在不支持 Accessibility 的输入区域（如某些 Electron 应用），被动探测可能无法纠偏
