import Cocoa
import SwiftUI

public class AboutWindow: NSWindow {
    public static var sharedController: AboutWindowController?
    
    public static func show() {
        if let existing = sharedController {
            existing.window?.presentDialog()
            return
        }
        
        let controller = AboutWindowController()
        sharedController = controller
        controller.showWindow(nil)
        controller.window?.presentDialog()
    }
}

public class AboutWindowController: NSWindowController, NSWindowDelegate {
    public init() {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: AboutView.size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "About MacAmp" // the menu item says MacAmp...; MacAmp is based on Winamp 2.95, not Winamp
        window.isReleasedWhenClosed = false
        window.center()
        
        window.hidesOnDeactivate = false
        
        super.init(window: window)
        window.delegate = self
        
        let content = AboutView(onClose: { [weak self] in
            self?.close()
        })
        window.installScaledDialog(content, size: AboutView.size)
        window.center()
    }
    
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func windowWillClose(_ notification: Notification) {
        AboutWindow.sharedController = nil
    }
}
