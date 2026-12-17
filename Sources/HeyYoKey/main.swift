import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let controller = AppController()
    app.setActivationPolicy(.accessory)
    // メニューは見えないが、入力欄で コピー・ペーストのショートカットを使えるようにする
    let edit = NSMenu(title: "編集")
    edit.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    let editItem = NSMenuItem()
    editItem.submenu = edit
    let mainMenu = NSMenu()
    mainMenu.addItem(editItem)
    app.mainMenu = mainMenu
    controller.start()
    // keep a strong reference for the app's lifetime
    AppController.shared = controller
}
NSApplication.shared.run()
