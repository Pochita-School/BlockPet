import Cocoa

// ─────────────────────────────────────────────
// 업데이트 설정: 릴리스를 올리는 깃허브 저장소 "아이디/저장소이름"
// 예) "Pochita-School/BlockPet"   ← 저장소가 정해지면 여기 한 줄만 바꾸면 돼요
// ─────────────────────────────────────────────
enum UpdateConfig {
    static let repo = "Pochita-School/BlockPet"
}

// 켤 때 깃허브의 최신 릴리스를 확인하고, 새 버전이 있으면 "업데이트" 버튼 하나로 바꿔 줌
final class Updater: NSObject {
    static let shared = Updater()
    var beforeQuit: (() -> Void)?        // 끄기 전에 펫 상태 저장
    private var busy = false

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
    private var bundleID: String { Bundle.main.bundleIdentifier ?? "" }

    // MARK: 확인

    func check(userInitiated: Bool) {
        guard !busy else { return }
        let repo = UpdateConfig.repo
        guard repo.contains("/"), !repo.hasPrefix("OWNER"),
              let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            if userInitiated { alert("업데이트 저장소가 아직 정해지지 않았어요.", "Sources/Updater.swift 맨 위의 repo를 채운 뒤 다시 만들어 주세요.") }
            return
        }
        busy = true
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("BlockPet", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            DispatchQueue.main.async {
                self.busy = false
                self.handle(data: data, status: (resp as? HTTPURLResponse)?.statusCode ?? 0, userInitiated: userInitiated)
            }
        }.resume()
    }

    private func handle(data: Data?, status: Int, userInitiated: Bool) {
        guard status == 200, let data = data,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tag = json["tag_name"] as? String else {
            if userInitiated {
                alert("업데이트를 확인하지 못했어요.",
                      status == 404 ? "아직 올라온 릴리스가 없어요." : "인터넷 연결을 확인하고 다시 해 주세요.")
            }
            return
        }
        let latest = Updater.clean(tag)
        guard Updater.isNewer(latest, than: currentVersion) else {
            if userInitiated { alert("지금이 최신 버전이에요.", "v\(currentVersion)") }
            return
        }
        let assets = json["assets"] as? [[String: Any]] ?? []
        guard let zip = assets.first(where: { ($0["name"] as? String)?.lowercased().hasSuffix(".zip") == true }),
              let dl = (zip["browser_download_url"] as? String).flatMap({ URL(string: $0) }),
              dl.scheme == "https" else {
            if userInitiated { alert("새 버전 v\(latest)에 받을 파일이 없어요.", "릴리스에 .zip 파일을 올렸는지 확인해 주세요.") }
            return
        }
        var notes = (json["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if notes.count > 500 { notes = String(notes.prefix(500)) + "…" }

        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "새 버전이 있어요 (v\(latest))"
        a.informativeText = "지금 버전: v\(currentVersion)" + (notes.isEmpty ? "" : "\n\n" + notes)
        a.addButton(withTitle: "업데이트")
        a.addButton(withTitle: "나중에")
        if a.runModal() == .alertFirstButtonReturn { install(from: dl, version: latest) }
    }

    // MARK: 설치

    private func install(from url: URL, version: String) {
        let target = Bundle.main.bundleURL
        if target.path.contains("/AppTranslocation/") {
            alert("앱을 응용 프로그램 폴더로 옮겨 주세요.",
                  "다운로드 폴더에서 바로 연 앱은 스스로 바꿀 수 없어요. Finder에서 블록 펫을 응용 프로그램 폴더로 옮긴 뒤 다시 열고 업데이트해 주세요.")
            return
        }
        busy = true
        URLSession.shared.downloadTask(with: url) { tmp, resp, _ in
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            var work: URL?
            if ok, let tmp = tmp {
                // 받은 파일은 이 함수가 끝나면 지워지므로 바로 옮겨 둠
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("BlockPetUpdate-\(UUID().uuidString)")
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let zip = dir.appendingPathComponent("update.zip")
                if (try? FileManager.default.moveItem(at: tmp, to: zip)) != nil { work = dir }
            }
            DispatchQueue.main.async {
                self.busy = false
                guard let dir = work else {
                    self.alert("새 버전을 받지 못했어요.", "인터넷 연결을 확인하고 다시 해 주세요.")
                    return
                }
                self.unpackAndSwap(dir: dir, target: target, version: version)
            }
        }.resume()
    }

    private func unpackAndSwap(dir: URL, target: URL, version: String) {
        let out = dir.appendingPathComponent("unzipped")
        guard run("/usr/bin/ditto", ["-x", "-k", dir.appendingPathComponent("update.zip").path, out.path]) == 0,
              let items = try? FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil),
              let newApp = items.first(where: { $0.pathExtension == "app" }),
              let newBundle = Bundle(url: newApp), newBundle.bundleIdentifier == bundleID else {
            alert("받은 파일이 블록 펫 앱이 아니에요.", "업데이트를 멈췄어요. 지금 앱은 그대로예요.")
            return
        }
        _ = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])   // 다음에 열 때 경고가 안 뜨게

        // 앱이 꺼진 뒤 바꿔 끼우고 다시 여는 작은 스크립트
        let script = dir.appendingPathComponent("swap.sh")
        let text = """
        #!/bin/bash
        set -u
        PID="$1"; NEW="$2"; DEST="$3"
        case "$DEST" in *.app) ;; *) exit 1 ;; esac
        case "$NEW" in *.app) ;; *) exit 1 ;; esac
        for i in $(seq 1 100); do kill -0 "$PID" 2>/dev/null || break; sleep 0.1; done
        BACKUP="${DEST%.app}.update-backup.app"
        rm -rf "$BACKUP"
        if mv "$DEST" "$BACKUP"; then
          if ditto "$NEW" "$DEST"; then
            rm -rf "$BACKUP"
            xattr -dr com.apple.quarantine "$DEST" 2>/dev/null
            open "$DEST"
            exit 0
          fi
          rm -rf "$DEST"
          mv "$BACKUP" "$DEST"
        fi
        # 자동으로 못 바꿨을 때: 새 앱을 다운로드 폴더에 두고 알려 줌
        SAVE="$HOME/Downloads/BlockPet-\(version).app"
        rm -rf "$SAVE"; ditto "$NEW" "$SAVE"
        open -R "$SAVE"
        osascript -e 'display alert "업데이트를 자동으로 바꾸지 못했어요" message "다운로드 폴더에 새 블록 펫을 두었어요. 예전 앱 자리에 옮겨 넣어 주세요."' >/dev/null 2>&1
        open "$DEST"
        """
        do {
            try text.write(to: script, atomically: true, encoding: .utf8)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), newApp.path, target.path]
            try p.run()
        } catch {
            alert("업데이트를 시작하지 못했어요.", "지금 앱은 그대로예요.")
            return
        }
        beforeQuit?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NSApp.terminate(nil) }
    }

    // MARK: 도우미

    @discardableResult
    private func run(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    static func clean(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet(charactersIn: "vV \n"))
    }

    // "0.10.0" > "0.9.2" 처럼 숫자로 비교
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            clean(s).split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}
