import SwiftUI
import GitLoomCore

/// Responsive layout breakpoints and shared metric label constants for GitLoom.
public enum LayoutMetrics {
    public static let compactBreakpoint: CGFloat = 960
    public static let localBranchTipsCardTitle = "Local branch tips in range"

    public static func isCompact(width: CGFloat) -> Bool {
        width < compactBreakpoint
    }
}

/// Light workspace palette and accessible lane/stroke styling for GitLoom.
public enum GitLoomTheme {
    public static let canvas = color(0xFCFDFA)
    public static let surfaceCard = Color.white
    public static let surfaceElevated = color(0xF0F3ED)
    public static let toolbar = color(0xF6F8F4)
    public static let elevatedBorder = color(0xD4DDD5)
    public static let hairline = color(0xE7EDE7)
    public static let primaryInk = color(0x15231B)
    public static let mutedSage = color(0x4D5E53)
    public static let forest = color(0x233A2C)
    public static let accent = color(0x31582A)
    public static let lime = color(0xC7F852)
    public static let limeInk = color(0x202E0C)
    public static let selected = color(0xF2FDD7)
    public static let selectedTab = color(0xE9F3E4)

    public static let mint = color(0x1A6244)
    public static let amber = color(0x775105)
    public static let lilac = color(0x69437C)
    public static let sky = color(0x245E71)
    public static let coral = color(0x953B43)
    public static let sage = color(0x3C6442)
    public static let additionBackground = color(0xE6F6ED)
    public static let deletionBackground = color(0xFCEBED)
    public static let warningBackground = color(0xFFF3D0)

    public static func color(for role: LanePaletteRole) -> Color {
        switch role {
        case .mint: return mint
        case .amber: return amber
        case .lilac: return lilac
        case .sky: return sky
        case .coral: return coral
        case .sage: return sage
        }
    }

    public static func strokeStyle(for style: EdgeStrokeStyle, lineWidth: CGFloat = 2.2) -> StrokeStyle {
        switch style {
        case .solid:
            return StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        case .dashed:
            return StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: [6, 4])
        case .dashDot:
            return StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: [7, 3, 2, 3])
        case .dotted:
            return StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: [2, 3.5])
        }
    }

    private static func color(_ hex: UInt32) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

public struct GitLoomCardModifier: ViewModifier {
    public var cornerRadius: CGFloat = 12
    public var padding: CGFloat = 14

    public init(cornerRadius: CGFloat = 12, padding: CGFloat = 14) {
        self.cornerRadius = cornerRadius
        self.padding = padding
    }

    public func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(GitLoomTheme.surfaceCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(GitLoomTheme.elevatedBorder, lineWidth: 1)
            )
    }
}

extension View {
    public func gitLoomCard(cornerRadius: CGFloat = 12, padding: CGFloat = 14) -> some View {
        modifier(GitLoomCardModifier(cornerRadius: cornerRadius, padding: padding))
    }
}
