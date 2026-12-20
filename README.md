# NWF 150 Connect

这是基于 [CarWithin](https://github.com/xmz28/CarWithin) 的个人 iPhone 版本，只保留五羊本田 NWF150 仪表。原始授权和来源见 [LICENSE](LICENSE) 与 [第三方声明](THIRD_PARTY_NOTICES.txt)。

实车联调前请查看[已知问题与验证清单](KNOWN_ISSUES.md)，重点关注画面停更、首帧黑屏和锁屏恢复。

## 在 Mac 上运行

用 Xcode 打开 [NWF 150 Connect.xcodeproj](NWF%20150%20Connect.xcodeproj)，选择同名 Scheme 和 iPhone 模拟器，按 ⌘R。调试构建的首页有「预览竖屏布局」，只展示比例和静态示意图，不使用 GPS，也不连接仪表。

本项目使用独立应用标识 `local.nwf150.connect`。安装到 iPhone 需要配置签名。启动本机 CarPlay 另需有效的 MFi 配件身份，仓库不包含身份文件。新应用不会自动继承旧应用的 Wi-Fi 配置和钥匙串。不要把身份文件或密码放进 Git。

## 接车前的准备

1. 在仪表打开手机互联，退出原厂 App 的投屏，用 iPhone 加入仪表 Wi-Fi。
2. 点首页右上角的设置，输入仪表 Wi-Fi 名称和密码，点击「保存网络配置」。仪表 IP 留空会尝试同一网段的 `.1` 地址，也可以手动填写。
3. 返回首页，点「开始投屏」。手机显示 CarPlay 画面后，仍需在仪表上确认实际出画。点击「停止投屏」结束会话。

默认显示完整 CarPlay，声音走 iPhone 或已连接的耳机。开启「优先显示地图」后，仪表等到 CarPlay 地图副屏有画面才切换，手机保留主屏。前台自动连接、后台保持和蓝牙车把按键均默认关闭。快捷指令可使用启动和停止操作，URL 分别为 `nwf150connect://start` 与 `nwf150connect://stop`。

仅 Debug 构建提供浏览器调试。它替代仪表输出，同一网络内的设备能查看和控制画面。只在可信网络中手动开启，进入后台会停止调试。设置中的诊断页可以查看日志。

## 适配依据与测试

[画面配置](App/NWF150.swift) 沿用上游 NWF150 智能扶手版的 600 × 726、30 fps、H.264 和 4 Mbit/s。仪表端通过 [PXC](App/PxcConnection.swift) 协商编码尺寸，视频由 [NWF150Output](App/NWF150Output.swift) 按请求逐帧发送。部分协议字段沿用上游取值。NWF150 Pro 的仪表固件、真实出画、锁屏持续投屏和断线重连仍需实车验证。

在仓库根目录运行以下命令。改动工程文件列表后可先用 `python3 Tools/generate_project.py` 重新生成 Xcode 工程。

```sh
bash Tools/test_nwf150.sh
swift test
bash Tools/test_wifi_credentials.sh
bash Tools/test_first_video.sh
bash Tools/test_media_timing.sh
bash Tools/test_audio.sh
```

[模拟仪表](Tools/NWF150Smoke.swift) 在回环地址建立两次独立连接，检查控制应答、600 × 725 到 600 × 726 的偶数对齐、拉帧与空响应后恢复。测试使用合成数据，不能证明真车视频解码或 CarPlay 已通过认证。
