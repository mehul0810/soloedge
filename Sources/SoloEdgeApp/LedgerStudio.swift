import SwiftUI

struct StudioPrimary: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 18).frame(minHeight: 38)
            .background(LinearGradient(colors: [InvoiceStudio.cobalt, InvoiceStudio.emphasis],
                                       startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 10))
            .brightness(configuration.isPressed ? -0.1 : 0)
            .opacity(enabled ? 1 : 0.5)
            .contentShape(Rectangle())
    }
}

struct StudioHeader<Controls: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let controls: () -> Controls

    private var heading: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 36, weight: .bold)).tracking(-1)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.system(size: 18)).foregroundStyle(.secondary)
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                heading.fixedSize()
                Spacer(minLength: 0)
                HStack(spacing: 14, content: controls).fixedSize()
            }
            VStack(alignment: .leading, spacing: 12) {
                heading
                ScrollView(.horizontal) { HStack(spacing: 10, content: controls) }.fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24).padding(.vertical, 14)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.32))
    }
}

private struct StudioMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for line: [CGPoint] in [
            [.init(x: 46, y: 35), .init(x: 25, y: 35), .init(x: 18, y: 42), .init(x: 25, y: 50),
             .init(x: 41, y: 50), .init(x: 48, y: 58), .init(x: 41, y: 65), .init(x: 18, y: 65)],
            [.init(x: 84, y: 35), .init(x: 62, y: 35), .init(x: 55, y: 42), .init(x: 55, y: 58),
             .init(x: 62, y: 65), .init(x: 84, y: 65)],
            [.init(x: 55, y: 50), .init(x: 77, y: 50)]
        ] {
            path.addLines(line)
        }
        return path.applying(.init(scaleX: rect.width / 100, y: rect.height / 100))
    }
}

struct StudioSidebar: View {
    @Binding var page: WorkspacePage
    let profile: String
    let change: () -> Void
    let settings: () -> Void
    let backupWarning: String?
    @Environment(\.colorScheme) private var scheme
    @State private var more = false

    private let secondary: [WorkspacePage] = [.clients, .retainers, .payments, .payouts, .corrections, .transfers]

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 9) {
                StudioLogo()
                Text("SoloEdge").font(.system(size: 22, weight: .bold)).tracking(-0.8)
                Spacer()
            }.padding(.horizontal, 10).padding(.top, 16)
            Button(action: change) {
                HStack {
                    Image(systemName: "briefcase")
                    Text(profile).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                }.padding(.horizontal, 12).frame(height: 36)
                    .background(.background.opacity(0.8), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.09)))
            }.buttonStyle(.plain).padding(.horizontal, 4).help("Switch profile · " + profile)
                .accessibilityLabel("Switch Profile, " + profile)
            ScrollView {
                VStack(spacing: 3) {
                    links([.overview, .invoices, .expenses, .projects, .reports])
                    DisclosureGroup("More", isExpanded: $more) {
                        links(secondary)
                    }.padding(.top, 6)
                }
            }
            if let backupWarning {
                Button("Backup needs attention", action: settings).buttonStyle(.link).help(backupWarning)
            }
            Button(action: settings) {
                row("Settings", symbol: "gearshape", selected: false)
            }.buttonStyle(.plain).padding(.bottom, 10)
        }
        .padding(.horizontal, 10)
        .background(scheme == .light ? Color(red: 0.93, green: 0.95, blue: 0.975) : Color(nsColor: .windowBackgroundColor))
        .onChange(of: page, initial: true) { if secondary.contains(page) { more = true } }
    }

    private func links(_ pages: [WorkspacePage]) -> some View {
        ForEach(pages, id: \.self) { item in
            Button { page = item } label: {
                row(item.rawValue, symbol: item.symbol, selected: page == item)
            }.buttonStyle(.plain).accessibilityAddTraits(page == item ? .isSelected : [])
        }
    }

    private func row(_ text: String, symbol: String, selected: Bool) -> some View {
        HStack(spacing: 13) {
            Image(systemName: symbol).frame(width: 21).foregroundStyle(selected ? .primary : .secondary)
                .accessibilityHidden(true)
            Text(text).fontWeight(selected ? .semibold : .regular)
            Spacer(minLength: 0)
        }.font(.system(size: 15)).padding(.horizontal, 12).frame(minHeight: 43)
            .foregroundStyle(selected && scheme == .light ? InvoiceStudio.cobalt : Color.primary)
            .background(selected ? InvoiceStudio.cobalt.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
    }
}

struct StudioLogo: View {
    var body: some View {
        StudioMark().stroke(.white, style: .init(lineWidth: 3, lineJoin: .bevel))
            .frame(width: 38, height: 38)
            .background(InvoiceStudio.cobalt, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }
}

struct StudioSheetHeader: View {
    let title: String
    let subtitle: String
    var showsDivider = true

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 25, weight: .bold)).tracking(-0.5)
                .accessibilityAddTraits(.isHeader)
            if !subtitle.isEmpty {
                Text(subtitle).font(.system(size: 14)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22).padding(.vertical, 16)
        .studioSurface()
        .overlay(alignment: .bottom) {
            if showsDivider { Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1) }
        }
    }
}

private struct StudioSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.background(scheme == .light ? Color(red: 0.97, green: 0.98, blue: 0.99) :
                            Color(nsColor: .windowBackgroundColor))
            .tint(scheme == .light ? InvoiceStudio.cobalt : Color.accentColor)
    }
}

extension View {
    func studioSurface() -> some View { modifier(StudioSurface()) }

    func studioForm() -> some View {
        formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(InvoiceStudio.paper)
            .font(.system(size: 14))
            .monospacedDigit()
    }

    func studioFooter() -> some View {
        padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .studioSurface()
            .overlay(alignment: .top) { Divider() }
    }
}
