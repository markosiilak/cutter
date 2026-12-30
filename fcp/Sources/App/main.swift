// Container app: macOS only loads an extension that ships inside an app.
import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let alert = NSAlert()
alert.messageText = "Cutter for Final Cut"
alert.informativeText = "Laiendus on paigaldatud. Ava Final Cut Pro ja vali Window > Extensions > Cutter."
app.activate()
alert.runModal()
