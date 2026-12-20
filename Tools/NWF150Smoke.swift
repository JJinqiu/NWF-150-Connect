import Foundation

private enum NWF150TestError: Error { case failed(String) }

private final class NWF150Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func set(_ value: Value) { lock.lock(); self.value = value; lock.unlock() }
    func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }
}

private func nwf150Expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw NWF150TestError.failed(message) }
}

private func acceptNWF150Probe(_ listener: TailingSocket, address: String) throws -> TailingSocket {
    let accepted = DispatchSemaphore(value: 0)
    let result = NWF150Box<Result<TailingSocket, Error>?>(nil)
    DispatchQueue.global().async {
        result.set(Result { try listener.accept(remoteIP: address) })
        accepted.signal()
    }
    guard accepted.wait(timeout: .now() + 5) == .success, let outcome = result.get() else {
        listener.close()
        throw NWF150TestError.failed("PXC session did not connect to mock probe listener")
    }
    return try outcome.get()
}

/// 两款车共用同一套握手。NWF 输入取自 #303 的尺寸和命令，载荷为合成数据，未假定 Pro 固件相同。
/// 在回环接口建立完整会话，退出时关闭各通道，让下一次启动能复用相同端口。
func dashboardSession(identity: TailingIdentity) throws {
    let address = "127.0.0.1"
    let probe = try TailingSocket.listening(localIP: address, port: 10930)
    defer { probe.close() }
    let phone = TailingPhoneInfo(package: "test", versionCode: 18, model: "iPhone", systemVersion: "18.0",
                                 width: 600, height: 726, rotation: 1)
    let capturedLogs = NWF150Box<[String]>([])
    let connection = PxcConnection(localIP: address, targetIP: address, phone: phone, dashboard: "NWF150",
                                   identityProvider: { identity },
                                   log: { line in capturedLogs.set(capturedLogs.get() + [line]) })
    defer { connection.close() }
    let started = DispatchSemaphore(value: 0)
    let startError = NWF150Box<Error?>(nil)
    DispatchQueue.global().async {
        defer { started.signal() }
        do { try connection.start() }
        catch { print("NWF150 start failed", error); startError.set(error) }
    }
    func connect(_ port: UInt16) throws -> TailingSocket {
        let socket = try TailingSocket.create()
        try socket.connect(localIP: address, remoteIP: address, port: port)
        return socket
    }
    func control(_ socket: TailingSocket, _ command: UInt32, identifier: UInt32 = 0, _ payload: Data = Data()) throws -> TailingProtocol.Control {
        try socket.write(TailingProtocol.control(command, identifier: identifier, payload: payload))
        return try TailingProtocol.readControl { try socket.readExactly($0, timeout: 2) }
    }
    func media(_ socket: TailingSocket, _ command: UInt16, token: UInt32 = 1, _ payload: Data = Data()) throws -> TailingProtocol.Auxiliary {
        try socket.write(TailingProtocol.auxiliary(command, token: token, payload: payload))
        return try TailingProtocol.readAuxiliary { try socket.readExactly($0, timeout: 2) }
    }

    let probeSocket = try acceptNWF150Probe(probe, address: address)
    defer { probeSocket.close() }
    let probeReq = try TailingProtocol.readControl { try probeSocket.readExactly($0, timeout: 2) }
    try nwf150Expect(probeReq.command == 0x70000010, "NWF150 10930 probe command")
    let probeJSON = try TailingProtocol.object(probeReq.payload)
    try nwf150Expect((probeJSON["packageName"] as? String) == "com.sundirohonda.app", "NWF150 probe packageName")
    try probeSocket.write(TailingProtocol.control(0x70000011, payload: TailingProtocol.json(["status": true])))

    let main = try connect(10922)
    defer { main.close() }
    let primaryAck = try control(main, 0x10000, identifier: 7)
    try nwf150Expect(primaryAck.command == 0x10001 && primaryAck.identifier == 7, "NWF150 primary channel identifier echo")
    let infoAck = try control(main, 0x10010, identifier: 8, try TailingProtocol.json([
        "HUName": "TYW22-2200", "HUID": "SDH-SIMULATED-HUID", "channel": "66660748", "flavor": 65584
    ]))
    try nwf150Expect(infoAck.command == 0x10011 && infoAck.identifier == 8, "NWF150 clientInfo reply")
    let infoJSON = try TailingProtocol.object(infoAck.payload)
    try nwf150Expect((infoJSON["package"] as? String) == "com.sundirohonda.app", "NWF150 clientInfo package")
    try nwf150Expect((infoJSON["phoneOs"] as? String) == "Android", "NWF150 clientInfo phoneOs")
    try nwf150Expect((infoJSON["supportFunctionEx"] as? Int) == 0, "NWF150 supportFunctionEx")

    let speedAck = try control(main, 0x10690, identifier: 9, try TailingProtocol.json(["usbSpeed": 0, "wifiSpeed": 0]))
    try nwf150Expect(speedAck.command == 0x10691 && speedAck.identifier == 9, "NWF150 querySpeed ack")

    let secondary = try connect(10922)
    defer { secondary.close() }
    try nwf150Expect(try control(secondary, 0x20000, identifier: 10).command == 0x20001, "NWF150 secondary channel")
    let ssid = "NWF150-TEST"
    let authAck = try control(secondary, 0x103b0, identifier: 11, try TailingProtocol.json(["ssid": ssid, "password": "SECRET-PASSWORD-123"]))
    try nwf150Expect(authAck.command == 0x103b1 && authAck.identifier == 11 && authAck.payload.isEmpty, "NWF150 0x103b0 ack")
    try nwf150Expect(!capturedLogs.get().contains { $0.contains("SECRET-PASSWORD-123") }, "NWF150 0x103b0 must redact password in logs")
    let capAck = try control(secondary, 0x10040, identifier: 12, try TailingProtocol.json(["maxNaviIcon": 80, "supportFunction": 0]))
    try nwf150Expect(capAck.command == 0x10041 && capAck.identifier == 12, "NWF150 0x10040 ack")
    let timeAck = try control(secondary, 0x10450, identifier: 13)
    try nwf150Expect(timeAck.command == 0x10451 && timeAck.identifier == 13, "NWF150 0x10450 time reply")
    let timeJSON = try TailingProtocol.object(timeAck.payload)
    try nwf150Expect((timeJSON["dateTime"] as? String)?.isEmpty == false, "NWF150 time JSON dateTime")
    let unknownEvenAck = try control(secondary, 0x10490, identifier: 14)
    try nwf150Expect(unknownEvenAck.command == 0x10491 && unknownEvenAck.identifier == 14, "NWF150 unknown even command auto-ack")
    try secondary.write(TailingProtocol.control(0x00030040, payload: Data()))
    let hbAck = try control(secondary, 0x70000000, identifier: 15)
    try nwf150Expect(hbAck.command == 0x70000001 && hbAck.identifier == 15, "NWF150 one-way skipped & heartbeat acked")
    // 仪表等待这两条控制应答后才发媒体配置，缺失任何一条都应使测试超时失败。
    let status = try control(secondary, 0x10740, identifier: 16, Data(repeating: 0, count: 21))
    try nwf150Expect(status.command == 0x10741 && status.identifier == 16, "NWF150 状态应答")
    let log = try control(secondary, 0x10780, identifier: 17, Data("{}".utf8))
    try nwf150Expect(log.command == 0x10781 && log.identifier == 17, "NWF150 日志应答")

    let aux = try connect(10921)
    defer { aux.close() }
    // 竖屏上报 600×725、帧率 0。直接断言线上的小端字节，避免用协商函数生成预期值。
    let configBody = Data([0x58, 0x02, 0xd5, 0x02, 0, 0, 0, 0, 2, 0, 0, 0])
    let configAck = try media(aux, 16, token: 42, configBody)
    let expectedReply = Data([2, 0, 0, 0, 0x58, 0x02, 0xd6, 0x02, 0])
    try nwf150Expect(configAck.command == 17 && configAck.token == 42 && configAck.payload == expectedReply,
                      "NWF150 媒体配置应答不匹配")
    let startAck = try media(aux, 112, token: 43)
    try nwf150Expect(startAck.command == 113 && startAck.token == 43, "NWF150 media dataStart reply")

    let video = try connect(10920)
    defer { video.close() }
    try nwf150Expect(started.wait(timeout: .now() + 4) == .success, "NWF150 handshake completed")
    if let error = startError.get() { throw error }
    try nwf150Expect(connection.mediaSize == .init(width: 600, height: 726, fps: 30), "NWF150 协商尺寸或参考帧率错误")

    // Pull 1: empty frame response (4 zero bytes)
    try video.write(TailingProtocol.auxiliary(114, token: 100))
    try connection.waitForH264Request()
    try connection.sendEmptyFrame()
    try nwf150Expect(try video.readExactly(4, timeout: 2) == Data([0, 0, 0, 0]), "NWF150 empty frame reply")

    // Pull 2: real H.264 Annex-B frame without timestamp trailer
    let sample = Data([0, 0, 0, 1, 0x67, 0x42, 0x00, 0x1e, 0, 0, 0, 1, 0x65, 0x88])
    try video.write(TailingProtocol.auxiliary(114, token: 101))
    try connection.waitForH264Request()
    try connection.sendH264(sample, keyframe: true)
    let header = try video.readExactly(4, timeout: 2)
    try nwf150Expect(Int(header.uint32LE(0)) == sample.count, "NWF150 H.264 frame length")
    try nwf150Expect(try video.readExactly(sample.count, timeout: 2) == sample, "NWF150 H.264 frame bytes")
    // 用空响应模拟暂时没有新画面，随后发送不同的字节标记。这里只验证传输，不依赖视频解码器。
    for token in UInt32(102)...105 {
        try video.write(TailingProtocol.auxiliary(114, token: token))
        try connection.waitForH264Request()
        try connection.sendEmptyFrame()
        try nwf150Expect(try video.readExactly(4, timeout: 2) == Data(count: 4), "NWF150 空响应异常")
    }
    let next = Data([0, 0, 0, 1, 0x65, 0x89, 0x01])
    try video.write(TailingProtocol.auxiliary(114, token: 106))
    try connection.waitForH264Request()
    try connection.sendH264(next, keyframe: true)
    try nwf150Expect(try video.readExactly(4 + next.count, timeout: 2) == Data([7, 0, 0, 0]) + next,
                      "NWF150 暂停后未收到新数据")
    print("PASS: NWF150 模拟仪表 600×725 → 600×726@30，控制应答、连续拉帧、空响应后恢复传输")
}


@main enum NWF150Smoke {
    static func main() throws {
        try nwf150Expect(NWF150.width == 600 && NWF150.height == 726 && NWF150.fps == 30
                         && NWF150.bitrate == 4_000_000, "NWF150 固定输出配置")
        for payload in [Data(), Data([0, 0, 0, 0]), Data([0xff, 0xff, 0xff, 0xff])] {
            do {
                _ = try PxcConnection.captureConfiguration(payload)
                throw NWF150TestError.failed("接受了无效尺寸")
            } catch is TailingError {}
        }
        // 256 字节的 AVCC 长度前缀与 Annex B 起始码相似，必须按长度解包。
        let nal = Data([0x65]) + Data(repeating: 0x77, count: 255)
        let frame = try H264AnnexB.convertFromAVCC(Data([0, 0, 1, 0]) + nal)
        try nwf150Expect(frame == Data([0, 0, 0, 1]) + nal, "H.264 长度前缀转换")
        try nwf150Expect(H264AnnexB.containsNAL(type: 5, in: frame), "H.264 关键帧识别")
        let identity = try TailingIdentity.generate()
        for _ in 0..<2 {
            try dashboardSession(identity: identity)
        }
    }
}
