// Container app: macOS only loads an extension that ships inside an app.
import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let alert = NSAlert()
alert.messageText = "Cutter for Final Cut"
alert.informativeText = "The extension is installed. Open Final Cut Pro and choose Window > Extensions > Cutter."
app.activate()
alert.runModal()
