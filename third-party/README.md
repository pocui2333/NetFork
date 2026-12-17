# USB 组件

NetFork 通过 [TetherKit 0.1.5](https://github.com/XiaoMiku01/TetherKit/tree/v0.1.5) 接入安卓 RNDIS 网络。`bin/tetherkit-cli` 通过 `@loader_path/libusb-1.0.0.dylib` 加载同目录下的动态库。

[libusb 1.0.30 源码](libusb-1.0.30.tar.bz2) 来自 [libusb 官方发行包](https://github.com/libusb/libusb/releases/tag/v1.0.30)，SHA-256 为 `fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf`。随附动态库基于 Homebrew 的 x86_64 构建。

在 Intel Mac 上，从项目根目录运行以下命令可重新构建并替换动态库。

```bash
mkdir -p build
tar -xjf third-party/libusb-1.0.30.tar.bz2 -C build
(
  cd build/libusb-1.0.30
  ./configure --enable-shared --disable-static
  make
)
cp build/libusb-1.0.30/libusb/.libs/libusb-1.0.0.dylib bin/
codesign --force --sign - bin/libusb-1.0.0.dylib
(cd bin && shasum -a 256 tetherkit-cli libusb-1.0.0.dylib > SHA256SUMS)
./build.sh
```

运行中的助手从 `/usr/local/libexec/netfork` 加载驱动。重新安装 NetFork 后，新库随驱动一起更新。
