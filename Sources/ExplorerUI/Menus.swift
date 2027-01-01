import AppKit
import ExplorerCore

/// What can be done with nodes, in the menu of the program, that of the toolbar, and with a right click
@MainActor
enum NodeMenu {
    static func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = tag
        return item
    }

    /// Nodes of the types that applications share
    static func types() -> [NSMenuItem] {
        Kind.common.map { type, title in
            let item = item(title, #selector(WindowController.addTypedNode))
            item.representedObject = type
            return item
        }
    }

    static func items(isContext: Bool = false) -> [NSMenuItem] {
        let special = { (key: Int) in String(UnicodeScalar(UInt32(key))!) }
        let typed = NSMenuItem(title: "Add Inside", action: nil, keyEquivalent: "")
        typed.submenu = NSMenu(title: "Add Inside")
        typed.submenu!.items = types()
        var items = [
            item("Add Node After", #selector(WindowController.addNodeAfter), "\r"),
            item("Add Node Inside", #selector(WindowController.addNodeInside), "\r", [.command, .shift]), typed, .separator(),
            item("Rename", #selector(WindowController.renameNode)), item("Remove", #selector(WindowController.removeNodes)),
        ]
        if !isContext {
            items += [
                .separator(), item("Move Up", #selector(WindowController.moveNode), special(NSUpArrowFunctionKey), [.command, .option], tag: 0),
                item("Move Down", #selector(WindowController.moveNode), special(NSDownArrowFunctionKey), [.command, .option], tag: 1),
                item("Move into the One Above", #selector(WindowController.moveNode), special(NSRightArrowFunctionKey), [.command, .option], tag: 2),
                item("Move Out", #selector(WindowController.moveNode), special(NSLeftArrowFunctionKey), [.command, .option], tag: 3),
            ]
        }
        return items + [.separator(), item("Write a Comment", #selector(WindowController.writeComment), isContext ? "" : "m", [.command, .shift])]
    }
}

@MainActor
func mainMenu() -> NSMenu {
    let item = NodeMenu.item
    func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let result = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        result.submenu = NSMenu(title: title)
        result.submenu!.items = items
        return result
    }
    let services = menu("Services", [])
    NSApp.servicesMenu = services.submenu
    let recent = menu("Open Recent", [item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:)), "", [], 0)])
    // The system finds the menu by this
    recent.submenu!.perform(NSSelectorFromString("_setMenuName:"), with: "NSRecentDocumentsMenu")
    let window = menu("Window", [
        item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", .command, 0), item("Zoom", #selector(NSWindow.performZoom(_:)), "", .command, 0),
        .separator(), item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), "", .command, 0),
    ])
    NSApp.windowsMenu = window.submenu
    let help = menu("Help", [])
    NSApp.helpMenu = help.submenu

    let main = NSMenu()
    main.items = [
        menu("Binc Explorer", [
            item("About Binc Explorer", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "", .command, 0), .separator(), services, .separator(),
            item("Hide Binc Explorer", #selector(NSApplication.hide(_:)), "h", .command, 0),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], 0),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:)), "", .command, 0), .separator(),
            item("Quit Binc Explorer", #selector(NSApplication.terminate(_:)), "q", .command, 0),
        ]),
        menu("File", [
            item("New", #selector(NSDocumentController.newDocument(_:)), "n", .command, 0), item("Open…", #selector(NSDocumentController.openDocument(_:)), "o", .command, 0),
            item("Open Address…", #selector(WindowController.openAddress), "o", [.command, .shift], 0), recent, .separator(), item("Close", #selector(NSWindow.performClose(_:)), "w", .command, 0),
            item("Save…", #selector(NSDocument.save(_:)), "s", .command, 0), item("Save As…", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift], 0),
            item("Save a Copy…", #selector(NSDocument.saveTo(_:)), "", .command, 0), .separator(),
            menu("Server", [
                item("New Document on a Server…", #selector(WindowController.newOnServer), "", .command, 0),
                item("Put a Copy on a Server…", #selector(WindowController.putOnServer), "", .command, 0), .separator(),
                item("Rename or Move on Server…", #selector(WindowController.moveOnServer), "", .command, 0),
                item("Put into the Trash…", #selector(WindowController.deleteOnServer), "", .command, 0),
            ]), .separator(),
            item("Name This Version…", #selector(WindowController.addSnapshot), "k", [.command, .shift], 0),
            item("Remove Old History…", #selector(WindowController.removeHistory), "", .command, 0), .separator(),
            item("Import XML…", #selector(WindowController.importXML), "", .command, 0),
            item("Allow References", #selector(WindowController.allowReferences), "", .command, 0),
        ]),
        menu("Edit", [
            item("Undo", #selector(WindowController.undoEdit), "z", .command, 0), item("Redo", #selector(WindowController.redoEdit), "z", [.command, .shift], 0),
            .separator(), item("Cut", #selector(NSText.cut(_:)), "x", .command, 0), item("Copy", #selector(NSText.copy(_:)), "c", .command, 0),
            item("Paste", #selector(NSText.paste(_:)), "v", .command, 0), item("Select All", #selector(NSResponder.selectAll(_:)), "a", .command, 0), .separator(),
            item("Find", #selector(WindowController.find), "f", .command, 0), item("Find Next", #selector(WindowController.findNext), "g", .command, 1),
            item("Find Previous", #selector(WindowController.findNext), "g", [.command, .shift], -1),
        ]),
        menu("Node", NodeMenu.items()),
        menu("View", [
            item("As Tree", #selector(WindowController.showAs), "1", .command, 0), item("As Columns", #selector(WindowController.showAs), "2", .command, 1),
            .separator(), item("Expand All", #selector(WindowController.expandAll), "", .command, 0),
            item("Collapse All", #selector(WindowController.collapseAll), "", .command, 0), .separator(),
            item("Node", #selector(WindowController.showTab), "3", .command, 0), item("Comments", #selector(WindowController.showTab), "4", .command, 1),
            item("History", #selector(WindowController.showTab), "5", .command, 2), .separator(),
            item("Go Back to Now", #selector(WindowController.showNow), "", .command, 0), .separator(),
            item("Show Files and Servers", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control], 0),
            item("Show Inspector", #selector(NSSplitViewController.toggleInspector(_:)), "i", [.command, .option], 0), .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control], 0),
        ]),
        window, help,
    ]
    return main
}
