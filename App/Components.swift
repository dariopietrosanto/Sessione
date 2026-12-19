import AppKit
import SwiftUI

struct MarkdownText: View {
    let text: String
    var body: some View {
        Text(Self.attributed(text))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func attributed(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

struct ProgressBar: View {
    var value: Double
    var tint: Color = .accentColor
    var height: CGFloat = 8
    var marker: Double? = nil

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(value > 0 ? height : 0, geo.size.width * min(1, max(0, value))))
                if let m = marker {
                    Rectangle().fill(Color.primary.opacity(0.55))
                        .frame(width: 2, height: height + 6)
                        .offset(x: geo.size.width * min(1, max(0, m)) - 1)
                }
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.35), value: value)
    }
}

struct Ring: View {
    var value: Double
    var tint: Color
    var lineWidth: CGFloat = 10
    var secondary: Double? = nil

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: lineWidth)
            if let s = secondary {
                Circle().trim(from: 0, to: min(1, max(0, s)))
                    .stroke(tint.opacity(0.28), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Circle().trim(from: 0, to: min(1, max(0, value)))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(.easeOut(duration: 0.4), value: value)
    }
}

struct CourseBadge: View {
    @EnvironmentObject var model: AppModel
    let courseId: String
    var body: some View {
        Text(model.state.short(courseId))
            .font(.caption.weight(.bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(model.state.color(courseId).opacity(0.18), in: Capsule())
            .foregroundStyle(model.state.color(courseId))
    }
}

struct StatusBadge: View {
    let status: ReadinessStatus
    var color: Color {
        switch status {
        case .onTrack: return .green
        case .atRisk: return .orange
        case .behind: return .red
        case .done: return .secondary
        }
    }
    var body: some View {
        Label(status.label, systemImage: status == .onTrack ? "checkmark.circle.fill" : status == .done ? "flag.fill" : "exclamationmark.triangle.fill")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()
    }
}

extension View {
    /// Superficie a scheda: chiara su fondo grigio, con bordo e ombra leggerissimi.
    func cardStyle(radius: CGFloat = 14) -> some View {
        self
            .background(Color.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.045), radius: 3, y: 1)
    }

    /// Contenuto di pagina centrato, con margini e fondo coerenti.
    func page(maxWidth: CGFloat = 1100) -> some View {
        self
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: maxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
    }
}

extension Color {
    /// Fondo delle pagine (grigio chiaro / quasi nero).
    static let page = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.115, alpha: 1) : NSColor(red: 0.953, green: 0.953, blue: 0.962, alpha: 1)
    })
    /// Fondo delle schede (bianco / grigio scuro).
    static let card = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.17, alpha: 1) : .white
    })
}

/// Intestazione di pagina: titolo grande e una riga di contesto.
struct PageHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 28, weight: .bold))
                if let subtitle {
                    Text(subtitle).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            trailing
        }
    }
}

extension PageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = EmptyView()
    }
}

/// Etichetta a capsula.
struct Pill: View {
    let text: String
    var tint: Color = .secondary
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(tint.opacity(0.13), in: Capsule())
        .foregroundStyle(tint)
    }
}

/// Pallino col colore del corso e la sigla.
struct CourseTag: View {
    @EnvironmentObject var model: AppModel
    let courseId: String
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(model.state.color(courseId)).frame(width: 7, height: 7)
            Text(model.state.short(courseId)).fontWeight(.semibold)
        }
    }
}

/// Disposizione a capo automatico (per le "chip" delle attività).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    private func size(_ v: LayoutSubview, _ width: CGFloat) -> CGSize {
        let s = v.sizeThatFits(.unspecified)
        return s.width > width ? v.sizeThatFits(ProposedViewSize(width: width, height: nil)) : s
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = size(v, width)
            if x > 0 && x + s.width > width { x = 0; y += line + lineSpacing; line = 0 }
            x += s.width + spacing
            maxX = max(maxX, x - spacing)
            line = max(line, s.height)
        }
        return CGSize(width: min(maxX, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for v in subviews {
            let s = size(v, bounds.width)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += line + lineSpacing; line = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            line = max(line, s.height)
        }
    }
}

struct StatTile: View {
    let title: String
    let value: String
    var subtitle: String? = nil
    var symbol: String
    var tint: Color = .accentColor

    var body: some View {
        Card(padding: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(tint)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.caption).foregroundStyle(.secondary)
                    Text(value).font(.title3.weight(.semibold)).monospacedDigit()
                    if let s = subtitle { Text(s).font(.caption2).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct SectionTitle: View {
    let title: String
    var symbol: String? = nil
    var trailing: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline)
            Spacer()
            if let t = trailing { Text(t).font(.callout).foregroundStyle(.secondary) }
        }
    }
}

struct ConfidencePicker: View {
    let value: Int
    let onPick: (Int) -> Void
    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { i in
                Image(systemName: i <= value ? "circle.fill" : "circle")
                    .font(.system(size: 8))
                    .foregroundStyle(i <= value ? Color.accentColor : Color.secondary.opacity(0.5))
                    .onTapGesture { onPick(i) }
            }
        }
        .help("Chiarezza percepita: \(value)/5")
    }
}

func percent(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
