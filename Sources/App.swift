import Cocoa
import WebKit
import Carbon

// 화면 전체를 덮는 투명 패널. 클릭은 펫·메뉴 위에서만 받고 나머지는 아래 창으로 흘려보냄
final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }    // 이름 입력칸에 글자를 칠 수 있게
    override var canBecomeMain: Bool { false }
}

// 다른 앱을 쓰는 중에도 첫 클릭부터 펫을 잡을 수 있게
final class PetWebView: WKWebView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class App: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    private var panel: OverlayPanel!
    private var web: PetWebView!
    private var petItem: NSStatusItem!      // 메뉴 막대 칸 하나: 호감도 1등 동물 아이콘 + 배부름 %
    private var hotKey: EventHotKeyRef?
    private var timer: Timer?

    private var ready = false
    private var hitRects: [CGRect] = []     // 클릭을 받을 곳 (웹 화면 좌표)
    private var capture = false             // 간식을 들었거나 물렸거나 펫을 끄는 중이면 화면 전체 클릭을 받음
    private var biteTarget: CGPoint?        // 펫 입 위치 (웹 화면 좌표)
    private var lastWarp: CGPoint?          // 마지막으로 커서를 옮겨 둔 곳 (전역 좌표)
    private var biteStart: Date?            // 물기 시작한 때 (안전장치: 20초가 지나면 커서를 놓아 줌)
    private var lastPtr = CGPoint(x: -1, y: -1)
    private var lastWins = ""
    private var tickCount = 0

    private let saveKey = "blockpet"

    // MARK: - 시작

    func applicationDidFinishLaunching(_ note: Notification) {
        // 메뉴 막대: 칸 하나 (누르면 친구·간식 통합 메뉴)
        petItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        petItem.isVisible = true
        petItem.button?.title = "블록 펫"
        petItem.button?.imagePosition = .imageLeft
        petItem.button?.target = self
        petItem.button?.action = #selector(petClicked)

        // 메뉴 막대 칸이 안 보일 때를 위한 단축키: control + option + P
        installHotKey()

        // 웹 화면 준비: 저장해 둔 데이터를 페이지가 열리기 전에 넣어 줌
        let ucc = WKUserContentController()
        ucc.add(self, name: "pet")
        var savedJSON = "{}"
        if let s = UserDefaults.standard.string(forKey: saveKey),
           let d = s.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: d)) is [String: Any] {
            savedJSON = s
        }
        let ver = Updater.shared.currentVersion.replacingOccurrences(of: "\"", with: "")
        ucc.addUserScript(WKUserScript(source: "window.__macSaved = \(savedJSON); window.__macVersion = \"\(ver)\";",
                                       injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let conf = WKWebViewConfiguration()
        conf.userContentController = ucc

        panel = OverlayPanel(contentRect: frame(), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.ignoresMouseEvents = true

        web = PetWebView(frame: NSRect(origin: .zero, size: panel.frame.size), configuration: conf)
        web.autoresizingMask = [.width, .height]
        web.setValue(false, forKey: "drawsBackground")   // 배경 투명
        web.navigationDelegate = self
        panel.contentView = web

        guard let html = Bundle.main.url(forResource: "pet", withExtension: "html") else {
            let a = NSAlert()
            a.messageText = "pet.html 파일을 찾지 못했어요."
            a.informativeText = "build.sh로 앱을 다시 만들어 주세요."
            a.runModal()
            NSApp.terminate(nil)
            return
        }
        web.loadFileURL(html, allowingReadAccessTo: html.deletingLastPathComponent())
        panel.orderFrontRegardless()

        // 커서를 펫 입으로 옮길 때 잠깐 마우스가 멈추는 것을 끔
        CGEventSource(stateID: .combinedSessionState)?.localEventsSuppressionInterval = 0

        // 다른 앱을 클릭하면 열린 메뉴 닫기
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.js("__mac.outside()")
        }
        // 모니터 연결·해상도 변경
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)

        let t = Timer(timeInterval: 1.0 / 60.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t

        // 업데이트: 켜고 몇 초 뒤 새 버전이 있는지 확인 (있을 때만 창이 뜸)
        Updater.shared.beforeQuit = { [weak self] in self?.js("__mac.saveNow && __mac.saveNow()") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { Updater.shared.check(userInitiated: false) }
    }

    // 전역 단축키 (손쉬운 사용 권한이 필요 없는 방식)
    private func installHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { (_, _, user) -> OSStatus in
            guard let user = user else { return noErr }
            let app = Unmanaged<App>.fromOpaque(user).takeUnretainedValue()
            DispatchQueue.main.async { app.hotKeyPressed() }
            return noErr
        }, 1, &spec, me, nil)
        let id = EventHotKeyID(signature: OSType(0x424C4B50), id: 1)   // 'BLKP'
        RegisterEventHotKey(UInt32(kVK_ANSI_P), UInt32(controlKey | optionKey), id,
                            GetApplicationEventTarget(), 0, &hotKey)
    }

    func hotKeyPressed() { petClicked() }

    // 메뉴 막대와 Dock을 뺀 주 화면 영역
    private func frame() -> NSRect {
        (NSScreen.screens.first ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    }
    private var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? frame().maxY }

    @objc private func screensChanged() {
        panel.setFrame(frame(), display: true)
        lastWins = ""
    }

    // MARK: - 매 프레임 (1초에 60번)

    @objc private func tick() {
        guard ready else { return }
        tickCount += 1
        let f = panel.frame
        let m = NSEvent.mouseLocation
        let p = CGPoint(x: m.x - f.minX, y: f.maxY - m.y)   // 웹 화면 좌표 (왼쪽 위가 0,0)

        if let b = biteTarget, Date().timeIntervalSince(biteStart ?? Date()) < 20 {
            // 물린 동안: 흔든 거리를 알려 주고, 커서를 다시 입으로
            let target = CGPoint(x: f.minX + b.x, y: (primaryHeight - f.maxY) + b.y)
            if let last = lastWarp {
                let cur = CGPoint(x: m.x, y: primaryHeight - m.y)
                let d = hypot(cur.x - last.x, cur.y - last.y)
                if d > 0.5 { js("__mac.tug(\(Int(d.rounded())))") }
            }
            CGWarpMouseCursorPosition(target)
            lastWarp = target
            sendPointer(b)
        } else {
            lastWarp = nil
            sendPointer(p)
        }

        let inside = hitRects.contains { $0.insetBy(dx: -2, dy: -2).contains(p) }
        let stuck = biteStart.map { Date().timeIntervalSince($0) >= 20 } ?? false
        let ignore = !((capture && !stuck) || inside)
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }

        if tickCount % 15 == 0 { sendWindows() }
    }

    private func sendPointer(_ p: CGPoint) {
        let q = CGPoint(x: p.x.rounded(), y: p.y.rounded())
        if q == lastPtr { return }
        lastPtr = q
        js("__mac.ptr(\(Int(q.x)),\(Int(q.y)))")
    }

    // 다른 앱 창의 윗변을 펫 발판으로 알려 줌 (앞에 있는 창일수록 z가 큼)
    private func sendWindows() {
        let f = frame()
        let menuH = primaryHeight - f.maxY
        let me = ProcessInfo.processInfo.processIdentifier
        var list: [[String: Any]] = []
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var z = 1000
        for w in info {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? Int32) != me,
                  ((w[kCGWindowAlpha as String] as? Double) ?? 1) >= 0.1,
                  let bd = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: bd as CFDictionary),
                  let num = w[kCGWindowNumber as String] as? Int else { continue }
            z -= 1
            let x1 = r.minX - f.minX, x2 = r.maxX - f.minX, y = r.minY - menuH
            guard r.width >= 120, r.height >= 60, y >= 40, y < f.height - 40,
                  x2 > 0, x1 < f.width else { continue }
            list.append(["id": "w\(num)", "x1": Int(x1 + 8), "x2": Int(x2 - 8), "y": Int(y),
                         "h": Int(r.height), "z": z, "win": true])
        }
        guard let d = try? JSONSerialization.data(withJSONObject: list),
              let json = String(data: d, encoding: .utf8) else { return }
        let barX = itemX(petItem)
        let key = json + "|\(barX)"
        if key == lastWins { return }
        lastWins = key
        js("__mac.wins(\(json), \(barX))")
    }

    // 메뉴 막대 칸의 가운데 x (웹 화면 좌표)
    private func itemX(_ item: NSStatusItem) -> Int {
        guard let w = item.button?.window else { return Int(frame().width - 80) }
        return Int(w.frame.midX - panel.frame.minX)
    }

    @objc private func petClicked() { js("__mac.menu('pet', \(itemX(petItem)))") }

    // MARK: - 페이지에서 온 메시지

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any], let type = m["type"] as? String else { return }
        switch type {
        case "ready":
            ready = true
            lastWins = ""
        case "state":
            hitRects = (m["hit"] as? [[Double]] ?? []).compactMap { a in
                a.count == 4 ? CGRect(x: a[0], y: a[1], width: a[2], height: a[3]) : nil
            }
            capture = m["capture"] as? Bool ?? false
            if let b = m["bite"] as? [Double], b.count == 2 {
                if biteTarget == nil { biteStart = Date() }
                biteTarget = CGPoint(x: b[0], y: b[1])
            } else {
                biteTarget = nil
                biteStart = nil
            }
        case "save":
            if let s = m["data"] as? String { UserDefaults.standard.set(s, forKey: saveKey) }
        case "bar":
            updateBar(m)
        case "file":
            if let name = m["name"] as? String, let data = m["data"] as? String { saveFile(name, data) }
        case "open":
            if let s = m["url"] as? String, let u = URL(string: s), u.scheme == "mailto" {
                NSWorkspace.shared.open(u)
            }
        case "key":
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKey()
        case "update":
            Updater.shared.check(userInitiated: true)
        case "quit":
            NSApp.terminate(nil)
        default:
            break
        }
    }

    private func updateBar(_ m: [String: Any]) {
        if let s = m["petIcon"] as? String, let img = image(fromDataURL: s, size: NSSize(width: 24, height: 20)) {
            petItem.button?.image = img
        }
        if let t = m["petText"] as? String {
            // 아이콘이 있으면 숫자만, 아이콘이 아직 없으면 이름이라도 보이게
            petItem.button?.title = t.isEmpty ? (petItem.button?.image == nil ? "블록 펫" : "") : " " + t
        }
        if let t = m["tip"] as? String { petItem.button?.toolTip = t }
    }

    private func image(fromDataURL s: String, size: NSSize) -> NSImage? {
        guard let comma = s.firstIndex(of: ","),
              let data = Data(base64Encoded: String(s[s.index(after: comma)...])),
              let img = NSImage(data: data) else { return nil }
        img.size = size
        return img
    }

    // 캐릭터 규격 그림을 다운로드 폴더에 저장하고 Finder로 보여 줌
    private func saveFile(_ name: String, _ dataURL: String) {
        let safe = (name as NSString).lastPathComponent
        guard !safe.isEmpty, let comma = dataURL.firstIndex(of: ","),
              let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])),
              let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        var url = dir.appendingPathComponent(safe)
        let base = (safe as NSString).deletingPathExtension, ext = (safe as NSString).pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            n += 1
        }
        do {
            try data.write(to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            if let q = try? JSONSerialization.data(withJSONObject: url.lastPathComponent, options: .fragmentsAllowed),
               let qs = String(data: q, encoding: .utf8) {
                js("__mac.saved(\(qs))")
            }
        } catch {
            NSSound.beep()
        }
    }

    // MARK: - 페이지 이동은 막음 (메일 링크만 메일 앱으로)

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = action.request.url else { decisionHandler(.cancel); return }
        if u.isFileURL || u.scheme == "about" { decisionHandler(.allow); return }
        if u.scheme == "mailto" { NSWorkspace.shared.open(u) }
        decisionHandler(.cancel)
    }

    // 웹 화면이 멈추면 다시 불러옴
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        webView.reload()
    }

    private func js(_ s: String) {
        guard ready else { return }
        web.evaluateJavaScript(s, completionHandler: nil)
    }
}
