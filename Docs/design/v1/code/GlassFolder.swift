import SwiftUI

/// One of the three papers that stick out of a folder.
public enum FolderPaper {
    /// A small picture of a real file in the folder.
    case picture(Image)
    /// Drawn when a file has no picture: still in iCloud, private, or a type without one.
    case blank
}

/// A folder made of tinted glass. The front is drawn, it is not `glassEffect`: a grid of these scrolls smoothly.
public struct GlassFolder: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var solid
    @State private var hovering = false

    let name: String
    let count: Int
    let icon: String
    let color: Color
    let papers: [FolderPaper]
    let dueNote: String?
    let isSelected: Bool
    let isDropTarget: Bool

    public init(name: String, count: Int, icon: String, color: Color, papers: [FolderPaper],
                dueNote: String? = nil, isSelected: Bool = false, isDropTarget: Bool = false) {
        self.name = name; self.count = count; self.icon = icon; self.color = color
        self.papers = Array(papers.prefix(3)); self.dueNote = dueNote
        self.isSelected = isSelected; self.isDropTarget = isDropTarget
    }

    private var dark: Bool { scheme == .dark }
    private var raised: Bool { hovering || isSelected || isDropTarget }
    private var shade: Color { dark ? .black : .white }
    private var front: RoundedRectangle { RoundedRectangle(cornerRadius: 18, style: .continuous) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottom) {
                FolderBack().fill(color)
                    .overlay(FolderBack().fill(LinearGradient(colors: [shade.opacity(dark ? 0.30 : 0.35), shade.opacity(0.50)], startPoint: .top, endPoint: .bottom)))
                    .frame(height: 122)
                fan.offset(y: raised && !reduced ? -12 : 0)
                frontPanel
            }
            .frame(height: 158, alignment: .bottom)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(count == 1 ? "1 file" : "\(count.formatted()) files").font(.caption).foregroundStyle(.secondary)
                    .monospacedDigit().contentTransition(.numericText())
            }
            .padding(.horizontal, 4)
        }
        .padding(12)
        .background(Color.primary.opacity(isSelected ? 0.07 : hovering ? 0.04 : 0), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color(red: 0xE5 / 255, green: 0xB8 / 255, blue: 0x4B / 255), lineWidth: 2)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .onHover { hovering = $0 }
        .animation(DowseMotion.pick(DowseMotion.lift, reduced: reduced), value: raised)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([name, count == 1 ? "1 file" : "\(count) files", dueNote].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var fan: some View {
        HStack(spacing: -34) {
            ForEach(papers.indices, id: \.self) { i in
                paper(papers[i])
                    .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
                    .rotationEffect(.degrees(papers.count == 1 ? 1 : [-7, 1, 8][i]))
                    .offset(y: papers.count == 1 ? -4 : [4, -6, 6][i])
            }
        }
        .offset(y: -24)
        .frame(width: 20)
    }

    @ViewBuilder private func paper(_ paper: FolderPaper) -> some View {
        Group {
            switch paper {
            case .picture(let image): image.resizable().scaledToFill()
            case .blank:
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().fill(color.opacity(0.8)).frame(width: 34, height: 6)
                    ForEach([58, 66, 50, 62, 40, 60] as [CGFloat], id: \.self) { Capsule().fill(.black.opacity(0.18)).frame(width: $0, height: 3) }
                    Spacer(minLength: 0)
                }
                .padding(9).frame(width: 84, height: 108, alignment: .topLeading).background(Color(white: 0.97))
            }
        }
        .frame(width: 84, height: 108)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var frontPanel: some View {
        HStack(alignment: .bottom) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium))
                .foregroundStyle(dark ? AnyShapeStyle(.white) : AnyShapeStyle(color))
                .brightness(dark ? 0 : -0.28)
            Spacer(minLength: 4)
            if let dueNote {
                Text(dueNote).font(.caption2.weight(.semibold)).foregroundStyle(Color(red: 0x1A / 255, green: 0x14 / 255, blue: 0x08 / 255))
                    .lineLimit(1).fixedSize().padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color(red: 0xE5 / 255, green: 0xB8 / 255, blue: 0x4B / 255), in: Capsule())
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity).frame(height: 84, alignment: .bottom)
        .background { frontFill.clipShape(front) }
        .overlay(front.strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.45 : 0.95), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
    }

    /// The blurred papers stay still when the real ones rise, so hovering never blurs anything again.
    private var frontFill: some View {
        Color.clear.overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                color
                shade.opacity(dark ? 0.25 : 0.45)
                if !solid {
                    fan.blur(radius: 7).saturation(1.25)
                    color.opacity(dark ? 0.44 : 0.28)
                    shade.opacity(dark ? 0.15 : 0.22)
                }
                LinearGradient(colors: [.white.opacity(dark ? 0.13 : 0.35), .clear], startPoint: .top, endPoint: .center)
            }
        }
        .drawingGroup()
    }
}

/// The back of the folder, with its tab on the left.
public struct FolderBack: Shape {
    public init() {}
    public func path(in r: CGRect) -> Path {
        var p = Path()
        let c: CGFloat = 16, tab: CGFloat = 14, t = r.width * 0.40
        p.move(to: CGPoint(x: 0, y: c))
        p.addQuadCurve(to: CGPoint(x: c, y: 0), control: .zero)
        p.addLine(to: CGPoint(x: t - 10, y: 0))
        p.addCurve(to: CGPoint(x: t + 14, y: tab), control1: CGPoint(x: t + 2, y: 0), control2: CGPoint(x: t + 2, y: tab))
        p.addLine(to: CGPoint(x: r.width - c, y: tab))
        p.addQuadCurve(to: CGPoint(x: r.width, y: tab + c), control: CGPoint(x: r.width, y: tab))
        p.addLine(to: CGPoint(x: r.width, y: r.height - c))
        p.addQuadCurve(to: CGPoint(x: r.width - c, y: r.height), control: CGPoint(x: r.width, y: r.height))
        p.addLine(to: CGPoint(x: c, y: r.height))
        p.addQuadCurve(to: CGPoint(x: 0, y: r.height - c), control: CGPoint(x: 0, y: r.height))
        p.closeSubpath()
        return p
    }
}
