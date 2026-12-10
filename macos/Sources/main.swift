import Cocoa

// MyFLAC for Mac: a window around the web app (https://soiwibu.github.io/music/), plus what a web page can't do on its own:
// Google sign-in that lasts (Auth.swift), music that keeps playing with the window closed, and updating itself (Updater.swift).
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
