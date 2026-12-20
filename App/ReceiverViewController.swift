import UIKit
import SwiftUI
import ActivityKit
import Network

final class ReceiverViewController: UIViewController {
    typealias ProjectionCommand = ProjectionModel.ProjectionCommand
    private let model = ProjectionModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        title = "NWF 150 Connect"
        model.attach(to: self)
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "gearshape"),
            style: .plain, target: model, action: #selector(ProjectionModel.settings))
        navigationItem.rightBarButtonItem?.accessibilityLabel = "设置"
        let child = UIHostingController(rootView: Dashboard(controller: model))
        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            child.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        child.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        model.activate()
    }

    func disconnect() { model.disconnect() }
    func handleProjectionURL(_ url: URL) { model.handleProjectionURL(url) }
    func handleProjectionCommand(_ command: ProjectionCommand) { model.handleProjectionCommand(command) }
}

/// 只接收本机的 CarPlay。每次启动使用独立会话，旧监听器的异步回调不能接管新会话。
@MainActor
final class ProjectionModel: NSObject, ObservableObject {
    enum ProjectionCommand { case start, stop }
    private final class Session {
        let receiver = NativeReceiver()
        let phone = SameDeviceProbe()
        let browser = CarPlayControlBrowser()
        let network = NWPathMonitor(requiredInterfaceType: .wifi)
    }

    let videoSurface = H264Surface()
    private lazy var pip = CarPlayPictureInPicture(surface: videoSurface)
    private let keepAlive = BackgroundKeepAlive()
    private let handlebar = HandlebarBluetoothControl()
    private var identity: AccessoryIdentity?
    private var session: Session?
    private var pending: ProjectionCommand?
    private var probeID: UUID?
    private var timer: Timer?
    private var suppressed = false
    private var skippedFrames = false
    private var activity: Any?
    @Published private(set) var running = false
    @Published private(set) var hasVideo = false
    @Published private(set) var ready = false
    @Published private(set) var status = "等待连接"
    @Published private(set) var instrument = ""
    @Published private(set) var localIP: String?
    @Published var settingsPresented = false
    @Published var previewing = false
    @Published var ssid = WiFiPresetStore.selected()?.ssid ?? ""

    private weak var host: UIViewController?
    @Published var debugBrowser = false

    func attach(to host: UIViewController) {
        self.host = host
        let logger: (String) -> Void = { LocalDiagnosticLog.append($0) }
        videoSurface.onLog = logger
        videoSurface.onTouches = { [weak self] in self?.session?.receiver.touches(source: "local", $0) }
        videoSurface.onKeyframeNeeded = { [weak self] in self?.session?.receiver.requestKeyFrame(reason: $0) }
        keepAlive.onLog = logger
        handlebar.onLog = logger
        handlebar.onControl = { [weak self] control in
            self?.session?.receiver.press(control)
            if control == .siri { self?.handlebar.siriRequested() }
        }
        pip.onLog = logger
        pip.onFailure = { [weak self] in
            guard let self, self.running else { return }
            self.status = "画中画暂不可用"
            self.checkBackground()
        }
        pip.onStopped = { [weak self] in
            guard let self, self.running else { return }
            if UIApplication.shared.applicationState == .background { self.checkBackground() }
            else { self.restoreVideo() }
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(activate), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(background), name: UIApplication.didEnterBackgroundNotification, object: nil)
        #if DEBUG && targetEnvironment(simulator)
        let arguments = ProcessInfo.processInfo.arguments
        previewing = arguments.contains("--preview-layout")
        settingsPresented = arguments.contains("--preview-settings")
        #endif
        loadIdentity()
        ready = identity != nil
        localIP = ReceiverConfiguration.wifiIPv4Address()
        status = ready ? "准备就绪" : "尚未导入 MFi 身份"
    }

    func disconnect() {
        timer?.invalidate()
        timer = nil
        NotificationCenter.default.removeObserver(self)
        stop()
    }

    @objc func settings() {
        guard !running else { return }
        probeID = nil
        settingsPresented = true
    }

    private func log(_ message: String) { LocalDiagnosticLog.append(message) }

    func handleProjectionCommand(_ command: ProjectionCommand) {
        pending = command
        runPending()
    }

    private func runPending() {
        guard host?.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              let command = pending else { return }
        pending = nil
        switch command {
        case .start:
            guard !running else { return }
            guard !debugBrowser else { status = "浏览器调试仅支持手动启动"; return }
            previewing = false
            start()
        case .stop: stop()
        }
    }

    /// 画中画结束时系统会更换显示层，回到前台也可能需要重新请求关键帧。
    private func restoreVideo() {
        videoSurface.resumeAfterBackground(skippedFrames: skippedFrames)
        skippedFrames = false
    }

    @objc func activate() {
        refreshAddress()
        pip.returnedToForeground()
        if running {
            restoreVideo()
            session?.receiver.setNightMode(host?.traitCollection.userInterfaceStyle == .dark)
        }
        runPending()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkNetwork() }
        }
        checkNetwork()
    }

    @objc private func background() {
        timer?.invalidate()
        timer = nil
        probeID = nil
        if debugBrowser && running {
            stop("进入后台，已关闭浏览器调试")
        } else {
            checkBackground()
        }
    }

    private func checkBackground() {
        guard running, UIApplication.shared.applicationState == .background,
              !keepAlive.isRunning, !pip.canKeepSessionInBackground else { return }
        stop("已进入后台，投屏已停止")
    }

    /// 先用新旧地址判断会话是否失效，再处理快捷指令，避免新收到的停止指令被覆盖。
    private func refreshAddress() {
        let address = ReceiverConfiguration.wifiIPv4Address()
        if address != localIP {
            probeID = nil
            localIP = address
            if running { stop("Wi-Fi 已变化，请重新连接") }
            suppressed = false
        }
    }

    /// 仅在用户主动开启后探测已配置的仪表。手动停止后等待网络切换或再次手动连接。
    private func checkNetwork() {
        refreshAddress()
        guard let address = localIP, !running, !suppressed, !debugBrowser, !settingsPresented, !previewing, ready,
              !ssid.isEmpty, probeID == nil, UserDefaults.standard.bool(forKey: "autoConnect"),
              UIApplication.shared.applicationState == .active else { return }
        let manual = UserDefaults.standard.string(forKey: "dashboardIP") ?? ""
        guard let target = manual.isEmpty ? PxcConnection.gateway(for: address) : manual,
              target != address, TailingDiscovery.isOnSameSubnet(localIP: address, peerIP: target) else { return }
        let token = UUID()
        probeID = token
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let verified = PxcAutoStartProbe.verify(localIP: address, targetIP: target, port: 10930,
                package: PxcConnection.packageName)
            DispatchQueue.main.async {
                guard let self, self.probeID == token else { return }
                self.probeID = nil
                guard verified, !self.running, !self.previewing, !self.settingsPresented,
                      UIApplication.shared.applicationState == .active, address == ReceiverConfiguration.wifiIPv4Address()
                else { return }
                self.start()
            }
        }
    }

    func start() {
        guard !running, !settingsPresented else { return }
        probeID = nil
        suppressed = true
        guard let identity else { status = "需要有效的 MFi 身份才能投屏"; return }
        guard let preset = WiFiPresetStore.selected() else { settings(); return }
        guard let address = ReceiverConfiguration.wifiIPv4Address() else {
            status = "请先加入仪表 Wi-Fi"; return
        }
        localIP = address
        let defaults = UserDefaults.standard
        var config: ReceiverConfiguration
        do {
            let password = preset.isOpen ? "" : try WiFiCredentials.password(for: preset.ssid) ?? ""
            guard preset.isOpen || !password.isEmpty else { settings(); return }
            config = ReceiverConfiguration(address: address, ssid: preset.ssid, password: password,
                wifiChannel: preset.channel, audioEnabled: defaults.bool(forKey: "carAudio"),
                deviceID: ReceiverConfiguration.persistentDeviceID())
            config.motorcycleAddress = defaults.string(forKey: "dashboardIP") ?? ""
            config.tailingPhoneInfo = instrumentPhoneInfo()
            config.externalMapEnabled = defaults.bool(forKey: "mapOnly")
            if #unavailable(iOS 17.0) { config.usesLocalIOS16Compatibility = true }
            #if DEBUG
            if debugBrowser {
                config.videoOutputPort = 8080
                config.motorcycleAddress = nil
            }
            #endif
            try config.validate()
        } catch {
            status = error.localizedDescription
            return
        }
        let run = Session()
        session = run
        running = true
        // 锁屏保持期间前台定时器已暂停，Wi-Fi 断开仍应及时释放原监听端口。
        run.network.pathUpdateHandler = { [weak self, weak run] path in
            DispatchQueue.main.async {
                guard let self, let run, self.session === run else { return }
                self.refreshAddress()
                if path.status != .satisfied, self.session === run { self.stop("仪表 Wi-Fi 已断开") }
            }
        }
        run.network.start(queue: .global(qos: .utility))
        previewing = false
        host?.navigationItem.rightBarButtonItem?.isEnabled = false
        status = "正在启动 CarPlay…"
        instrument = config.videoOutputPort == nil ? "正在连接仪表…" : "浏览器调试 · http://\(address):8080"
        UIApplication.shared.isIdleTimerDisabled = true
        if defaults.bool(forKey: "backgroundAudio") { _ = keepAlive.start() }
        if defaults.bool(forKey: "handlebar"), let view = host?.view {
            handlebar.update(volume: true, actions: .navigation, restoreVolume: true, host: view)
        }
        let receiver = run.receiver
        let logger: (String) -> Void = { LocalDiagnosticLog.append($0) }
        receiver.onLog = logger
        run.browser.onLog = logger
        run.phone.onLog = logger
        receiver.onStartupMilestone = { [weak run] in run?.phone.noteStartupMilestone($0) }
        receiver.onControlVerified = { [weak run] in run?.phone.didVerifyControl() }
        receiver.onMotorcycleState = { [weak self, weak run] message in
            guard let self, let run, self.session === run else { return }
            self.instrument = message
        }
        receiver.onListening = { [weak self, weak run] port, prepared in
            guard let self, let run, self.session === run else { return }
            var live = prepared
            live.port = port
            run.browser.start()
            run.phone.start(configuration: live, identity: identity)
        }
        receiver.onProjectionVideoReady = { [weak self, weak run] in
            guard let self, let run, self.session === run else { return }
            run.phone.didReceiveVideo()
            self.status = "CarPlay 画面已就绪"
            self.updateActivity(video: true)
        }
        receiver.onVideo = { [weak self, weak run] data, codec in
            guard let self, let run, self.session === run else { return }
            if UIApplication.shared.applicationState == .background && !self.pip.canKeepSessionInBackground {
                self.skippedFrames = true
                return
            }
            do {
                try self.videoSurface.enqueue(accessUnit: data, codec: codec)
                if !self.hasVideo { self.hasVideo = true }
                self.pip.sourceMayBeReady()
            } catch { self.log(error.localizedDescription) }
        }
        receiver.onFailure = { [weak self, weak run] _ in
            guard let self, let run, self.session === run else { return }
            self.stop("连接失败，请查看诊断日志")
        }
        run.phone.onFinished = { [weak self, weak run] message in
            guard let self, let run, self.session === run else { return }
            self.stop(message)
        }
        receiver.setNightMode(host?.traitCollection.userInterfaceStyle == .dark)
        updateActivity(video: false)
        receiver.start(configuration: config, identity: identity)
    }

    func startPiP() {
        if !pip.start() { status = "画中画暂不可用" }
    }

    func press(_ control: CarPlayControl) { session?.receiver.press(control) }

    func stop(_ message: String = "投屏已停止") {
        suppressed = true
        probeID = nil
        previewing = false
        guard let run = session else { return }
        session = nil
        run.network.cancel()
        run.phone.stop()
        run.browser.stop()
        run.receiver.stop()
        handlebar.stop()
        keepAlive.stop()
        pip.stop { [weak self] in
            guard let self, self.session == nil else { return }
            self.videoSurface.reset()
        }
        if #available(iOS 16.2, *), let current = activity as? Activity<ProjectionActivity> {
            activity = nil
            Task { await current.end(nil, dismissalPolicy: .immediate) }
        }
        debugBrowser = false
        running = false
        hasVideo = false
        skippedFrames = false
        instrument = ""
        status = message
        host?.navigationItem.rightBarButtonItem?.isEnabled = true
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func updateActivity(video: Bool) {
        guard #available(iOS 16.2, *), ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let content = ActivityContent(state: ProjectionActivity.ContentState(phase: video ? .video : .connecting),
                                      staleDate: nil)
        if let current = activity as? Activity<ProjectionActivity> {
            Task { await current.update(content) }
        } else {
            do {
                activity = try Activity.request(attributes: ProjectionActivity(output: "NWF 150 Connect", startedAt: Date()),
                                                content: content, pushType: nil)
            } catch { log(error.localizedDescription) }
        }
    }
    func handleProjectionURL(_ url: URL) {
        guard url.scheme?.lowercased() == "nwf150connect",
              url.path.isEmpty, url.query == nil, url.fragment == nil,
              url.user == nil, url.password == nil, url.port == nil else { return }
        switch url.host?.lowercased() {
        case "start": handleProjectionCommand(.start)
        case "stop": handleProjectionCommand(.stop)
        default: break
        }
    }
    private func loadIdentity() {
        let importing = ProcessInfo.processInfo.arguments.contains("--import-mfi-identity")
        do {
            if importing {
                identity = try AccessoryIdentityStore.importFromDocuments()
                log(CWL("MFi 身份验证通过并已保存到本机 Keychain"))
                saveIdentityImportResult(CWL("success: MFi 身份已验证并保存到 Keychain"))
            } else if let keychainIdentity = try? AccessoryIdentityStore.load() {
                identity = keychainIdentity
                log(CWL("已从 Keychain 载入 MFi 身份，ECDSA 自检通过"))
            } else {
                identity = try AccessoryIdentityStore.loadFromBundle()
                log(CWL("已从内置资源载入 MFi 身份，ECDSA 自检通过"))
            }
        } catch {
            identity = nil
            log(CWL("请通过 Documents/IdentityImport 导入 certificate.p7b、leaf.cer 和 private.x963。错误：{1}", [String(describing: error.localizedDescription)]))
            if importing { saveIdentityImportResult("failure: \(error.localizedDescription)") }
        }
    }
    private func saveIdentityImportResult(_ result: String) {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let value = "\(ISO8601DateFormatter().string(from: Date()))\n\(result)\n"
        do {
            try value.write(to: documents.appendingPathComponent("identity-import-result.txt"), atomically: true, encoding: .utf8)
        } catch {
            log(CWL("无法保存身份导入结果：{1}", [String(describing: error.localizedDescription)]))
        }
    }
    private func instrumentPhoneInfo() -> TailingPhoneInfo {
        let screen = host?.view.window?.screen ?? UIScreen.main
        let rotation: Int
        switch host?.view.window?.windowScene?.interfaceOrientation {
        case .landscapeLeft: rotation = 1
        case .portraitUpsideDown: rotation = 2
        case .landscapeRight: rotation = 3
        default: rotation = 0
        }
        return TailingPhoneInfo(package: Bundle.main.bundleIdentifier ?? "NWF 150 Connect",
            versionCode: Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0,
            model: UIDevice.current.model, systemVersion: UIDevice.current.systemVersion,
            width: Int(screen.bounds.width * screen.scale), height: Int(screen.bounds.height * screen.scale), rotation: rotation)
    }
}
