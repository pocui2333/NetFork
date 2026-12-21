<img src="docs/icon.png" width="108" alt="NetFork">

# NetFork

NetFork 在 macOS 上按目标地址分配 IPv4 流量。默认出口为 Wi-Fi，代理出口为 USB。首次安装时代理节点名单为空。点击菜单栏的双箭头图标，可以切换出口、编辑名单，查看两个接口的实时速率和当日、当月流量。

## 安装

- macOS 13.3 或更高版本，已安装 Xcode 命令行工具。
- 支持 macOS 识别的 USB 网卡和 iPhone USB 网络共享。
- 安卓 RNDIS 网络共享使用 TetherKit。随附的 x86_64 驱动在 Apple Silicon 上通过 Rosetta 运行。

```bash
git clone https://github.com/pocui2333/NetFork.git
cd NetFork
```

在项目根目录选择一种安装方式。更新时，先停止分流并退出旧版。

| 授权方式 | 安装命令 |
| --- | --- |
| 使用管理员密码 | `./install.sh --require-password` |
| 为当前用户开启免密授权 | `./install.sh` |

安装脚本将应用安装到 `/Applications/NetFork.app`，将特权助手和驱动安装到 `/usr/local/libexec`。特权助手负责修改路由和防火墙规则。

安装后，运行 `./enable-passwordless.sh` 开启免密授权，运行 `./enable-passwordless.sh --disable` 撤销授权。

## 设置分流

1. 连接 Wi-Fi 和 USB 网络，打开 NetFork 菜单。
2. 在「默认出口」选择日常流量使用的网络，在「代理出口」选择代理节点使用的网络。
3. 打开「代理设置」，选择客户端和重启方式，填写 SOCKS5 地址和端口。代理 DNS 端口设为 `0` 时关闭单独探测。
4. 在「代理节点名单」中填写代理服务器的 IPv4 地址或域名，打开分流开关。

USB 一栏显示 en5 等系统网卡且已有 IP 时，随身 Wi-Fi 直接使用系统驱动。安卓驱动日志会保留历史记录。只有检测到 RNDIS 设备且没有可用的原生接口时，NetFork 才启动 TetherKit。

切换 Wi-Fi 时，NetFork 会合并网络通知，等待有效的默认网关，并在至少间隔 2 秒的两次采样中确认变化。仅续租 DHCP 且路由完整时不重新分流。网关、网卡或路由发生变化时，助手保留仍然匹配的路由，只更新差异。同一问题持续时，重试间隔依次为 15、30、60、120 秒，之后维持 120 秒。

自动修复和刷新路由都不会退出代理。MonoCloud 默认保持运行，旧版预设的自动重启选项升级后也会关闭。如确实需要，可在设置里重新选择自动重启，仅在手动开启分流或更换代理出口时生效。新连接按更新后的路由建立，已有长连接可能需要等到重连才会切换。

助手通过系统运行目录记录未完成的路由操作，恢复时核对目标、网关、作用域和静态路由标记。遇到无法确认归属的冲突路由时保留原路由并报错。

点击「刷新路由」重新应用当前策略。退出应用时，NetFork 停止分流。原网关可用时恢复原默认路由。

| 名单 | 何时生效 | 如何处理 |
| --- | --- | --- |
| Wi-Fi 名单 | 默认出口为 USB | 指定目标通过 Wi-Fi 访问 |
| USB 名单 | 默认出口为 Wi-Fi | 指定目标通过 USB 访问 |
| 代理节点名单 | 默认出口与代理出口不同 | 节点走代理出口，防火墙阻止节点流量从默认出口发出 |

路由名单支持 IPv4 地址、CIDR 网段和域名。每份名单最多 256 条规则，其中域名最多 64 个。名单不接受网关、本机地址或直连网段。域名规则作用于解析出的 IPv4 地址。

如果切换 Wi-Fi 后代理可用、直连却提示域名解析超时，可用 `scutil --dns` 查看当前 DNS 服务器，再用 `route -n get <DNS服务器的IPv4地址>` 检查实际出口。若 Wi-Fi 提供的 DNS 被旧名单误当成代理节点并导向 USB，先备份名单，确认该地址不承担代理服务后再移除对应规则并刷新路由。公开版默认代理节点名单为空，升级时会保留已有名单。

策略、名单和流量记录保存在 `~/Library/Application Support/NetFork/`。首次运行时，NetFork 从旧版 MonoSplit 目录导入已有配置。

## Git 与 SSH

以下脚本需单独接入 Git 或 OpenSSH。两者读取「代理设置」中的 SOCKS5 配置，均允许未列入「SSH 防直连名单」的本地目标直连。

- `git-ssh-proxy.sh` 用作 Git 的 SSH 命令。外部连接使用 SOCKS5，代理离线时连接失败。
- `ssh-proxy-cmd.sh` 用作 OpenSSH 的 `ProxyCommand`。代理不可用时，名单内的目标会被拦截，其他目标可直连。

名单保存在 `~/.config/netfork/proxy-only.txt`，每行一个目标，支持 `*` 通配符。初始名单为空，仅供这两个脚本使用。

## 命令行

安装特权助手后，可在项目根目录运行以下命令。

```bash
./start-split.command                               # 启动分流，按 Ctrl+C 停止
./split-route.sh                                    # 刷新已开启的分流
./split-route.sh example.com                        # 将目标加入 USB 名单并刷新
/usr/local/libexec/netfork-helper.sh status "$(id -un)"  # 查看状态
```

## 构建与测试

`./build.sh` 仅生成 `build/NetFork.app`。安装脚本会为应用添加本机临时签名，验证后将它移到「应用程序」，避免留下额外图标。Shell 测试使用模拟的网络命令。

```bash
bash tests/test_shell.sh
mkdir -p build/module-cache
swiftc -module-cache-path build/module-cache -o build/run_swift_tests \
  tests/run_swift_tests.swift \
  app/Sources/{Config,Models,HostTarget,ProxySettings,RouteRuleList,ProxyOnlyList,NetworkProbe,DailyTraffic,LogEntry,HelperClient,RouteRecovery}.swift
./build/run_swift_tests
./build.sh
```

## 许可证与第三方组件

NetFork 采用 [MIT 许可证](LICENSE)。

- [TetherKit 0.1.5](https://github.com/XiaoMiku01/TetherKit) 提供安卓 RNDIS 支持，采用 [MIT 许可证](bin/TETHERKIT-LICENSE.txt)。
- [libusb](https://github.com/libusb/libusb) 提供 USB 设备访问能力，由 TetherKit 动态链接，采用 [LGPL 2.1 或后续版本](bin/LIBUSB-LICENSE.txt)。仓库包含 [libusb 1.0.30 源码](third-party/libusb-1.0.30.tar.bz2) 和 [构建说明](third-party/README.md)。
