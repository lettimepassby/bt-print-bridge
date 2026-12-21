# bt-print-bridge

让 macOS 通过**蓝牙串口（SPP）**使用只支持 SPP 的标签打印机、小票打印机，打印对话框里能直接选到它。

## 为什么需要它

macOS 自带的蓝牙打印组件（`/usr/libexec/cups/backend/bluetooth`）只认带 **HCRP** 服务的打印机。很多标签打印机、小票打印机的蓝牙只提供 **SerialPort（SPP）**，结果是：

- 蓝牙能配对，但「添加打印机」里找不到它；
- 配对后很快显示"未连接"（经典蓝牙没有程序在用就会断开，这是正常的）；
- 系统虽然会生成 `/dev/cu.<设备名>`，但往里写数据并不会建立蓝牙连接。

## 原理

```
应用 → CUPS 队列（厂商驱动，把页面转成打印机指令）
     → socket://127.0.0.1:19100
     → bt-print-bridge（LaunchAgent，常驻后台）
     → 蓝牙 RFCOMM → 打印机
```

- 每来一个打印任务连接一次蓝牙（大约 1–3 秒），数据按 MTU 分块写出，打完就断开。
- 连不上打印机时直接重置 TCP 连接，CUPS 会把任务标成失败并按错误策略重试，不会悄悄丢掉。
- 只监听 `127.0.0.1`。

## 要求

- macOS，装好 Xcode Command Line Tools（用到 `swiftc`）。
- 打印机先在「系统设置 → 蓝牙」里配对好。
- 打印机厂商的 CUPS 驱动（PPD + 过滤器）。只有 Intel 版的驱动在 Apple 芯片的 Mac 上要先装 Rosetta：`softwareupdate --install-rosetta --agree-to-license`。

## 安装

```bash
make
./bt-print-bridge list            # 找到打印机的蓝牙地址，比如 aa-bb-cc-dd-ee-ff
./install.sh aa-bb-cc-dd-ee-ff    # 可选参数：[端口=19100] [RFCOMM通道=1]
```

`install.sh` 会编译程序，复制到 `~/Library/Application Support/BTPrintBridge/`，生成并启动 `~/Library/LaunchAgents/local.btprintbridge.plist`。重复执行就是更新。

然后建 CUPS 队列，PPD 用厂商驱动的（如果已经用 USB 装过同一台打印机，可以直接用 `/etc/cups/ppd/` 里那份）：

```bash
lpadmin -p MyPrinter_BT -E -v socket://127.0.0.1:19100 \
  -P /path/to/vendor.ppd -D "我的打印机（蓝牙）" -o printer-is-shared=false
lpadmin -p MyPrinter_BT -o printer-error-policy=retry-job
```

> 注意：URI 加 `?snmp=false` 会被 lpadmin 拒绝，不加就行。

## 测试与排错

```bash
# 用厂商驱动生成一份打印数据，直接通过蓝牙发出去（会出纸）
cupsfilter -p /path/to/vendor.ppd -m application/vnd.cups-raster test.txt > test.ras
PPD=/path/to/vendor.ppd /usr/libexec/cups/filter/<厂商过滤器> 1 user test 1 "" test.ras > test.prn
./bt-print-bridge send aa-bb-cc-dd-ee-ff test.prn

# 发一个空文件，只测能不能连上，不出纸
: > empty.prn && ./bt-print-bridge send aa-bb-cc-dd-ee-ff empty.prn

tail -f ~/Library/Logs/BTPrintBridge.log
```

## 卸载

```bash
./uninstall.sh
lpadmin -x MyPrinter_BT
```

## 已测试的设备

**新北洋 SNBC BTP-L530**，驱动「BTP-L530 CUPS V3.36」（过滤器 `rastertobplz`，BPLZ 指令，兼容 ZPL），macOS 27 / Apple 芯片。

这台打印机的几个特点：

- 驱动只有 x86_64 版，需要 Rosetta。
- 驱动输出是 `^XA…^PW640^LL…^FT0,416^XZ~DG000.GRF,<字节数>,80,<二进制位图>`，**结尾没有 `^XG`/`^PQ` 打印命令是正常的**：PPD 里的 `BitMap=0bitmap` 会让过滤器走位图模式，由固件直接打印下载的图像。
- PPD 的纸张名前面带序号：`580x120mm` 是 80×120mm，`1180x50mm` 是 80×50mm。
- SDP 里 SerialPort 公布的通道号每次连接后都会变（1→2→3…），但打印机任意通道号都能连上、正常打印。另有一个 `WeChat` 服务（通道 23）也带串口标识。所以本程序默认固定用通道 1，不按 SDP 自动选。
- 通过蓝牙发 ZPL 状态查询（`~HI`、`~HS`），打印机不回应。
