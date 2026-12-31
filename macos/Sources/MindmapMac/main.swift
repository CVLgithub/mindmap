import AppKit

#if DEBUG
let app = SelfCheckApplication.isWanted ? SelfCheckApplication.shared : NSApplication.shared
#else
let app = NSApplication.shared
#endif
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
