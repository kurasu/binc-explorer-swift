import AppKit
import Binc
import BincSync
import ExplorerCore

/// The symbol for a node, and its color if it isn't the usual one
@MainActor
func symbol(of node: Node) -> (name: String, color: NSColor) {
    if node.id == 0 { return ("doc.text", .secondaryLabelColor) }
    switch node.type {
    case Kind.task:
        switch node.taskStatus {
        case TaskStatus.open: return ("circle", .controlAccentColor)
        case "in-process": return ("circle.lefthalf.filled", .controlAccentColor)
        case TaskStatus.completed: return ("checkmark.circle.fill", .systemGreen)
        case "cancelled": return ("xmark.circle", .tertiaryLabelColor)
        default: return ("questionmark.circle", .systemOrange)
        }
    case Kind.person: return ("person.crop.circle", .systemBlue)
    case Kind.participant: return ("person", .systemBlue)
    case Kind.contact: return ("envelope", .systemBlue)
    case Kind.event: return ("calendar", .systemRed)
    case Kind.eventChange: return ("calendar.badge.exclamationmark", .systemRed)
    case Kind.bookmark: return ("bookmark", .systemTeal)
    case Kind.folder: return ("folder", .systemBlue)
    default: return (node.children.isEmpty ? "circle.fill" : "square.stack", .tertiaryLabelColor)
    }
}

@MainActor private var images: [String: NSImage] = [:]

@MainActor
func image(ofSymbol name: String) -> NSImage? {
    if let image = images[name] { return image }
    let small = name == "circle.fill"
    let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: small ? 5 : 13, weight: .regular))
    images[name] = image
    return image
}

/// Everybody sees the same color for somebody, as long as the names are the same
@MainActor
func color(of person: ServerDocument.Person) -> NSColor {
    let colors: [NSColor] = [.systemBlue, .systemPurple, .systemPink, .systemOrange, .systemGreen, .systemIndigo, .systemBrown, .systemTeal]
    return colors[person.name.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xffff } % colors.count]
}
