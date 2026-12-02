import AppKit
import SwiftUI

@MainActor
public final class FloatingShelfPanel {
    public static let shared = FloatingShelfPanel()

    public let model = FloatingShelfModel()
    private var panel: NSPanel?

    public var onTriggerTool: (@MainActor (RadialPetalAction, [URL]) -> Void)?

    private init() {}

    public func show(near point: CGPoint? = nil) {
        if let existing = panel {
            existing.orderFrontRegardless()
            return
        }

        // Open on the display under the cursor, not always the main one.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let screenSize = screen?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let screenOrigin = screen?.visibleFrame.origin ?? .zero

        // Default to right edge of main display
        let panelWidth: CGFloat = 290
        let panelHeight: CGFloat = 380

        let posX = point?.x ?? (screenOrigin.x + screenSize.width - panelWidth - 24)
        let posY = point?.y ?? (screenOrigin.y + (screenSize.height / 2.0) - (panelHeight / 2.0))

        let rect = NSRect(x: posX, y: posY, width: panelWidth, height: panelHeight)

        let shelfPanel = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        shelfPanel.isOpaque = false
        shelfPanel.backgroundColor = .clear
        shelfPanel.hasShadow = false
        shelfPanel.level = .floating
        // NSPanel hides on deactivate by default: after any FileCraft window lost focus the shelf vanished
        // while `panel` stayed non-nil, so the next toggle "closed" an invisible shelf.
        shelfPanel.hidesOnDeactivate = false
        shelfPanel.isReleasedWhenClosed = false
        shelfPanel.isMovableByWindowBackground = true
        shelfPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = FloatingShelfView(
            groupModel: model,
            onTriggerAction: { [weak self] action, urls in
                self?.onTriggerTool?(action, urls)
            },
            onClose: { [weak self] in
                self?.close()
            }
        )

        shelfPanel.contentView = NSHostingView(rootView: view)
        shelfPanel.orderFrontRegardless()
        self.panel = shelfPanel
    }

    public func toggle() {
        if panel != nil {
            close()
        } else {
            show()
        }
    }

    public func addFiles(_ urls: [URL]) {
        for url in urls {
            model.addFile(url: url)
        }
        show()
    }

    public func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}
