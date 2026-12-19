import SwiftUI

/// The top of a Studio page: a bold title with a grey count beside it, a line under it, and buttons on the right.
struct StudioPageHeader<Trailing: View>: View {
    let title: String
    var count: Int? = nil
    var caption: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(title).font(.studio(Studio.titleSize, .semibold)).foregroundStyle(Color.ink).lineLimit(1).minimumScaleFactor(0.75)
                    if let count, count > 0 {
                        Text(count, format: .number).font(.studio(Studio.bodySize)).foregroundStyle(Color.inkSubtle).monospacedDigit()
                            .contentTransition(.numericText())
                    }
                }
                if let caption { Text(caption).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkMuted).lineLimit(2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            trailing()
        }
        .padding(.horizontal, Spacing.page)
    }
}

extension StudioPageHeader where Trailing == EmptyView {
    init(title: String, count: Int? = nil, caption: String? = nil) {
        self.init(title: title, count: count, caption: caption, trailing: { EmptyView() })
    }
}

/// Shows the page's title in the bar only after its own `StudioPageHeader` has scrolled away. Put it on the `ScrollView`.
private struct StudioBarTitle: ViewModifier {
    let title: String
    let after: CGFloat
    @State private var isPast = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > after } action: { _, past in
                withAnimation(.studioBase) { isPast = past }
            }
            // A title in the bar makes the system draw a hard band across the page, and the soft kind blurs a title that is
            // resting right under the bar. So there is none until the page has moved.
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollEdgeEffectHidden(!isPast, for: .top)
            .navigationTitle(title)
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(title).font(.studio(16, .semibold)).foregroundStyle(Color.ink).lineLimit(1)
                        .opacity(isPast ? 1 : 0).accessibilityHidden(true)
                }
            }
    }
}

/// For a page whose name stays in the bar: a soft fade under the bar once the page has moved, instead of the system's hard band.
private struct StudioSoftBar: ViewModifier {
    @State private var isPast = false

    func body(content: Content) -> some View {
        if Studio.on {
            content
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 8 } action: { _, past in
                    withAnimation(.studioBase) { isPast = past }
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .scrollEdgeEffectHidden(!isPast, for: .top)
        } else { content }
    }
}

extension View {
    func studioSoftBar() -> some View { modifier(StudioSoftBar()) }
    func studioBarTitle(_ title: String, after: CGFloat = 40) -> some View { modifier(StudioBarTitle(title: title, after: after)) }
}

/// A row of things with its title: bold name, small grey caption beside it, "See all" on the right.
struct StudioSectionTitle<Trailing: View>: View {
    let title: String
    var caption: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.studio(Studio.sectionSize, .semibold)).foregroundStyle(Color.ink).lineLimit(1).layoutPriority(1)
            if let caption { Text(caption).font(.studio(Studio.metaSize)).foregroundStyle(Color.inkSubtle).lineLimit(1) }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, Spacing.page)
        .accessibilityAddTraits(.isHeader)
    }
}

extension StudioSectionTitle where Trailing == EmptyView {
    init(_ title: String, caption: String? = nil) { self.init(title: title, caption: caption, trailing: { EmptyView() }) }
}

/// "See all", as the label of a link.
struct StudioSeeAll: View {
    var body: some View {
        Text("See all").font(.studio(Studio.metaSize, .medium)).foregroundStyle(Color.inkMuted)
            .frame(minHeight: 44).contentShape(Rectangle())
            // The tall touch area must not push the title down.
            .padding(.vertical, -14)
    }
}

/// A quiet empty place: one line of what is missing, one of what will show here, perhaps one button.
struct StudioEmpty: View {
    var symbol: String? = nil
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 26, weight: .regular)).foregroundStyle(Color.inkSubtle)
                    .padding(.bottom, 6).accessibilityHidden(true)
            }
            Text(title).font(.studio(17, .semibold)).foregroundStyle(Color.ink)
            Text(message).font(.studio(Studio.labelSize)).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.studio(.primary)).padding(.top, 12)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 36)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
