import SwiftUI

struct Dashboard: View {
    @ObservedObject var controller: ProjectionModel
    @AppStorage("mapOnly") private var mapOnly = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                ZStack {
                    Color(red: 0.045, green: 0.10, blue: 0.16)
                    SurfaceView(surface: controller.videoSurface)
                        .opacity(controller.hasVideo ? 1 : 0)
                    if !controller.hasVideo {
                        RouteIllustration(preview: controller.previewing)
                    }
                }
                .aspectRatio(controller.previewing || controller.hasVideo ? CGFloat(NWF150.width) / CGFloat(NWF150.height) : 1.32, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .allowsHitTesting(controller.hasVideo)

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .foregroundStyle(controller.running ? Color.green : Color.secondary)
                        Text(controller.status).font(.headline)
                    }
                    if !controller.instrument.isEmpty {
                        Text(controller.instrument).font(.footnote).foregroundStyle(.secondary)
                    }
                    Divider()
                    HStack {
                        Label("仪表 Wi-Fi", systemImage: "wifi")
                        Spacer()
                        Text(controller.ssid.isEmpty ? "未设置" : controller.ssid).foregroundStyle(.secondary)
                    }
                    HStack {
                        Label("投屏模式", systemImage: "rectangle.portrait")
                        Spacer()
                        Text(mapOnly ? "优先显示地图" : "完整 CarPlay").foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline).padding(18)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))

                if controller.hasVideo {
                    HStack(spacing: 24) {
                        ForEach([CarPlayControl.home, .back, .siri], id: \.rawValue) { item in
                            Button { controller.press(item) } label: { Image(systemName: item.symbol) }
                                .accessibilityLabel(item.title)
                        }
                        Button { controller.startPiP() } label: { Image(systemName: "pip.enter") }
                            .accessibilityLabel("画中画")
                    }.font(.title2).buttonStyle(.bordered)
                }

                Button {
                    if controller.running { controller.stop() }
                    else if controller.ssid.isEmpty { controller.settings() }
                    else { controller.start() }
                } label: {
                    Label(controller.running ? "停止投屏" : controller.ssid.isEmpty ? "设置仪表 Wi-Fi" : "开始投屏",
                          systemImage: controller.running ? "stop.fill" : controller.ssid.isEmpty ? "wifi" : "play.fill")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 38)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .tint(controller.running ? .red : .blue)
                if !controller.running {
                    #if DEBUG
                    if controller.debugBrowser { Text("浏览器调试已开启，本次不会连接仪表。").foregroundStyle(.orange) }
                    Button(controller.previewing ? "退出示意预览" : "预览竖屏布局") { controller.previewing.toggle() }
                    #endif
                    Text("在仪表打开互联页面，用 iPhone 加入仪表 Wi-Fi，并结束原厂 App 的投屏。")
                        .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 16).frame(maxWidth: 540)
        }
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .sheet(isPresented: $controller.settingsPresented) { ConnectionSettings(controller: controller) }
    }
}

private struct SurfaceView: UIViewRepresentable {
    let surface: H264Surface
    func makeUIView(context: Context) -> H264Surface { surface }
    func updateUIView(_ uiView: H264Surface, context: Context) {}
}

/// 静态示意图只展示屏幕比例，不请求定位，也不建立仪表连接。
private struct RouteIllustration: View {
    let preview: Bool
    var body: some View {
        ZStack {
            Canvas { context, size in
                let w = size.width, h = size.height
                for i in -5...12 {
                    var road = Path()
                    let x = CGFloat(i) * w / 7
                    road.move(to: CGPoint(x: x, y: 0))
                    road.addLine(to: CGPoint(x: x - h * 0.44, y: h))
                    let y = CGFloat(i) * h / 6
                    road.move(to: CGPoint(x: 0, y: y))
                    road.addLine(to: CGPoint(x: w, y: y + w * 0.44))
                    context.stroke(road, with: .color(.white.opacity(0.055)), lineWidth: i % 3 == 0 ? 6 : 2)
                }
                var line = Path()
                line.move(to: CGPoint(x: 0.5*w, y: 0.69*h))
                line.addLine(to: CGPoint(x: 0.5*w, y: 0.52*h))
                line.addQuadCurve(to: CGPoint(x: 0.56*w, y: 0.46*h), control: CGPoint(x: 0.5*w, y: 0.46*h))
                line.addLine(to: CGPoint(x: 0.76*w, y: 0.46*h))
                line.addQuadCurve(to: CGPoint(x: 0.82*w, y: 0.4*h), control: CGPoint(x: 0.82*w, y: 0.46*h))
                line.addLine(to: CGPoint(x: 0.82*w, y: -4))
                for width: CGFloat in [17, 7] {
                    context.stroke(line, with: .color(.cyan.opacity(width == 7 ? 1 : 0.18)),
                                   style: StrokeStyle(lineWidth: width, lineCap: .round))
                }
            }
            GeometryReader { proxy in
                Image(systemName: "location.north.fill").font(.title2).foregroundStyle(.white)
                    .frame(width: 48, height: 48).background(.blue, in: Circle())
                    .overlay(Circle().stroke(.white, lineWidth: 3))
                    .position(x: proxy.size.width / 2, y: proxy.size.height * 0.69)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(preview ? "布局示意 · 非实时导航" : "五羊本田").font(.subheadline.weight(.medium)).foregroundStyle(.cyan)
                Text(preview ? "↱  300 m" : "NWF 150 Pro").font(.system(.largeTitle, design: .rounded, weight: .bold))
                Spacer()
                Text("600 × 726   ·   30 FPS   ·   H.264").font(.system(.footnote, design: .monospaced))
            }.foregroundStyle(.white).padding(22).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ConnectionSettings: View {
    @ObservedObject var controller: ProjectionModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = WiFiPresetStore.selected()?.ssid ?? ""
    @State private var open = WiFiPresetStore.selected()?.isOpen ?? false
    @State private var channel = String(WiFiPresetStore.selected()?.channel ?? 36)
    @State private var password = ""
    @State private var address = UserDefaults.standard.string(forKey: "dashboardIP") ?? ""
    @State private var notice: String?
    @AppStorage("mapOnly") private var mapOnly = false
    @AppStorage("autoConnect") private var autoConnect = false
    @AppStorage("carAudio") private var carAudio = false
    @AppStorage("handlebar") private var handlebar = false
    @AppStorage("backgroundAudio") private var backgroundAudio = false

    var body: some View {
        NavigationStack {
            Form {
                Section("仪表 Wi-Fi") {
                    TextField("Wi-Fi 名称", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onChange(of: name) { _ in password = "" }
                    Toggle("开放网络", isOn: $open)
                    if !open { SecureField("Wi-Fi 密码", text: $password) }
                    LabeledContent("信道") { TextField("36", text: $channel).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                    LabeledContent("仪表 IP") { TextField("自动", text: $address).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
                    Button("保存网络配置", action: save)
                    if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                }
                Section {
                    Toggle("优先显示地图", isOn: $mapOnly)
                    Toggle("前台自动连接", isOn: $autoConnect)
                    Toggle("后台保持投屏", isOn: $backgroundAudio)
                    Toggle("使用 CarPlay 音频", isOn: $carAudio)
                    Toggle("蓝牙车把按键", isOn: $handlebar)
                } footer: {
                    Text("关闭 CarPlay 音频时，声音走 iPhone 或已连接的蓝牙耳机。车把模式使用音量键选择，双击确认或返回。")
                }
                Section("诊断") {
                    LabeledContent("本机 Wi-Fi 地址", value: controller.localIP ?? "未连接")
                    LabeledContent("MFi 身份", value: controller.ready ? "已载入" : "未导入")
                    Button("查看日志") { showLogs = true }
                    #if DEBUG
                    Toggle("浏览器调试", isOn: $controller.debugBrowser)
                    if controller.debugBrowser { Text("仅在可信网络手动启动。调试时同一网络的设备可通过 8080 端口查看和控制画面，仪表输出暂停。").font(.footnote) }
                    #endif
                }
            }
            .navigationTitle("连接设置")
            .toolbar { Button("完成") { dismiss() } }
            .onAppear { if !name.isEmpty { password = (try? WiFiCredentials.password(for: name)) ?? "" } }
            .sheet(isPresented: $showLogs) { LogViewer() }
        }
    }

    @State private var showLogs = false
    private func save() {
        do {
            guard let number = UInt8(channel), (1...196).contains(number) else { throw ConfigurationError("信道范围为 1–196。") }
            guard open || !password.isEmpty else { throw ConfigurationError("请输入 Wi-Fi 密码。") }
            let ip = address.trimmingCharacters(in: .whitespacesAndNewlines)
            var config = ReceiverConfiguration(address: ReceiverConfiguration.wifiIPv4Address() ?? "0.0.0.0",
                ssid: name, password: open ? "" : password, deviceID: ReceiverConfiguration.persistentDeviceID())
            config.motorcycleAddress = ip
            try config.validate(requiresLocalAddress: false)
            try WiFiCredentials.save(config.password, for: name)
            WiFiPresetStore.upsert(ssid: name, channel: number, isOpen: open)
            UserDefaults.standard.set(ip, forKey: "dashboardIP")
            controller.ssid = name
            notice = WiFiCredentials.savedMessage(for: name)
        } catch { notice = error.localizedDescription }
    }
}

private struct LogViewer: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: DebugLogViewerController())
    }
    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
}
