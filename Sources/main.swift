import Cocoa

// 앱 시작점: 독(Dock)에 아이콘 없이, 메뉴 막대에만 보이는 앱으로 실행
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
