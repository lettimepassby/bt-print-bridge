// bt-print-bridge: 把本机 TCP 端口收到的打印数据通过蓝牙 SPP(RFCOMM) 转发给打印机。
// 用法:
//   bt-print-bridge serve <蓝牙地址> [端口=19100] [RFCOMM通道=1]
//   bt-print-bridge send  <蓝牙地址> <文件> [RFCOMM通道=1]
//   bt-print-bridge list                       列出已配对设备及其 RFCOMM 通道
//
// 通道默认固定为 1，不按 SDP 自动选：实测新北洋 BTP-L530 每次连接后公布的 SerialPort 通道号都会变
// (1→2→3…)，但任意通道号都能连上并正常打印；SDP 里另有一个 "WeChat" 服务(通道 23)也带串口标识，
// 按标识自动查找容易误选到它。
import Foundation
import IOBluetooth

setvbuf(stdout, nil, _IOLBF, 0)
func log(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    print("\(f.string(from: Date())) \(s)")
}

final class Delegate: NSObject, IOBluetoothRFCOMMChannelDelegate {
    var closed = false
    var received = Data()
    func rfcommChannelClosed(_ ch: IOBluetoothRFCOMMChannel!) { closed = true }
    func rfcommChannelData(_ ch: IOBluetoothRFCOMMChannel!, data p: UnsafeMutableRawPointer!, length: Int) {
        received.append(p.assumingMemoryBound(to: UInt8.self), count: length)
    }
}

final class Link {
    let device: IOBluetoothDevice
    let channelID: BluetoothRFCOMMChannelID
    var channel: IOBluetoothRFCOMMChannel?
    let delegate = Delegate()
    var sent = 0

    init?(address: String, channelID: UInt8) {
        guard let d = IOBluetoothDevice(addressString: address) else { return nil }
        device = d; self.channelID = channelID
    }

    func open(attempts: Int = 4) -> Bool {
        for i in 1...attempts {
            var ch: IOBluetoothRFCOMMChannel?
            let rc = device.openRFCOMMChannelSync(&ch, withChannelID: channelID, delegate: delegate)
            if rc == kIOReturnSuccess, let ch = ch, ch.isOpen() {
                channel = ch
                log("蓝牙已连接 \(device.name ?? "?") 通道 \(channelID)，MTU \(ch.getMTU())")
                return true
            }
            log(String(format: "蓝牙连接失败（第 %d 次）rc=0x%08x", i, rc))
            device.closeConnection()
            Thread.sleep(forTimeInterval: 3)
        }
        return false
    }

    func write(_ data: UnsafeRawBufferPointer) -> Bool {
        guard let ch = channel else { return false }
        let mtu = max(Int(ch.getMTU()), 64)
        var off = 0
        while off < data.count {
            let n = min(mtu, data.count - off)
            var chunk = [UInt8](data[off..<(off + n)])
            let rc = ch.writeSync(&chunk, length: UInt16(n))
            if rc != kIOReturnSuccess || delegate.closed {
                log(String(format: "蓝牙写入失败 rc=0x%08x，已发送 %d 字节", rc, sent))
                return false
            }
            off += n; sent += n
        }
        return true
    }

    func close() {
        // 给打印机一点时间收完缓冲区里的数据再断开
        let until = Date().addingTimeInterval(1.5)
        while Date() < until { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        channel?.close()
        let until2 = Date().addingTimeInterval(0.5)
        while Date() < until2 { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        device.closeConnection()
    }
}

func sendFile(address: String, path: String, channel: UInt8) -> Int32 {
    guard let data = FileManager.default.contents(atPath: path) else { log("读不到文件 \(path)"); return 2 }
    guard let link = Link(address: address, channelID: channel), link.open() else { return 1 }
    let ok = data.withUnsafeBytes { link.write($0) }
    log("发送 \(link.sent)/\(data.count) 字节")
    link.close()
    return ok ? 0 : 1
}

func serve(address: String, port: UInt16, channel: UInt8) -> Never {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    let b = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    guard b == 0, listen(fd, 4) == 0 else { log("监听 127.0.0.1:\(port) 失败：\(String(cString: strerror(errno)))"); exit(1) }
    log("监听 127.0.0.1:\(port) → 蓝牙 \(address) 通道 \(channel)")

    while true {
        let c = accept(fd, nil, nil)
        if c < 0 { continue }
        var tv = timeval(tv_sec: 60, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        log("收到打印任务")
        guard let link = Link(address: address, channelID: channel), link.open() else {
            // 连不上打印机：直接重置连接，让 CUPS 把任务标成失败并稍后重试，而不是悄悄吞掉
            var lg = linger(l_onoff: 1, l_linger: 0)
            setsockopt(c, SOL_SOCKET, SO_LINGER, &lg, socklen_t(MemoryLayout<linger>.size))
            Darwin.close(c)
            log("打印机连不上，任务退回给 CUPS")
            continue
        }
        var buf = [UInt8](repeating: 0, count: 65536)
        var total = 0, ok = true
        while true {
            let n = recv(c, &buf, buf.count, 0)
            if n == 0 { break }
            if n < 0 { log("读取任务数据出错：\(String(cString: strerror(errno)))"); ok = false; break }
            total += n
            if !buf.withUnsafeBytes({ link.write(UnsafeRawBufferPointer(rebasing: $0[0..<n])) }) { ok = false; break }
        }
        link.close()
        if !ok {
            var lg = linger(l_onoff: 1, l_linger: 0)
            setsockopt(c, SOL_SOCKET, SO_LINGER, &lg, socklen_t(MemoryLayout<linger>.size))
        }
        Darwin.close(c)
        log(ok ? "任务完成，转发 \(total) 字节" : "任务失败，已转发 \(link.sent)/\(total) 字节")
    }
}

func listDevices() -> Int32 {
    let devices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
    if devices.isEmpty { print("没有已配对的蓝牙设备（或本程序没有蓝牙权限）"); return 1 }
    for d in devices {
        var chans: [String] = []
        for r in (d.services as? [IOBluetoothSDPServiceRecord]) ?? [] {
            var ch: BluetoothRFCOMMChannelID = 0
            if r.getRFCOMMChannelID(&ch) == kIOReturnSuccess { chans.append("\(ch)(\(r.getServiceName() ?? "未命名"))") }
        }
        print("\(d.addressString ?? "?")  \(d.name ?? "?")  RFCOMM 通道: \(chans.isEmpty ? "无" : chans.joined(separator: ", "))")
    }
    return 0
}

let a = CommandLine.arguments
if a.count >= 3 && a[1] == "serve" {
    serve(address: a[2], port: a.count > 3 ? UInt16(a[3])! : 19100, channel: a.count > 4 ? UInt8(a[4])! : 1)
} else if a.count >= 4 && a[1] == "send" {
    exit(sendFile(address: a[2], path: a[3], channel: a.count > 4 ? UInt8(a[4])! : 1))
} else if a.count >= 2 && a[1] == "list" {
    exit(listDevices())
} else {
    print("用法: bt-print-bridge serve <地址> [端口] [通道] | send <地址> <文件> [通道] | list"); exit(64)
}
