import SwiftUI

/// Under a result: what to do with it next (`NextOffer`).
///
/// No menu and no scroll view, on purpose: the panel never becomes key, and a
/// click on something inside an `NSScrollView` would be swallowed (see
/// `CapsuleSubmenuView`). Everything there is unfolds in place, a group at a time.
struct NextStepsRow: View {
    @ObservedObject var model: PopBarPanelModel
    let offer: NextOffer
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Divider().opacity(0.6)
            if offer.choices.count > 1 { chooser }
            HStack(spacing: 6) {
                Text(L("next.title")).font(.system(size: 11)).foregroundStyle(.secondary)
                ForEach(offer.suggested) { action in
                    NextChip(action: action) { model.onNext?(action) }
                }
                Spacer(minLength: 0)
                NextChip(title: L("next.all"), symbol: offer.showsAll ? "chevron.up" : "chevron.down", isQuiet: true) {
                    change { $0.showsAll.toggle(); $0.openGroupID = nil }
                }
            }
            if offer.showsAll {
                FlowRows(spacing: 6) {
                    ForEach(offer.all) { action in
                        if action.hasChildren {
                            NextChip(action: action, isOpen: offer.openGroupID == action.id) {
                                change { $0.openGroupID = $0.openGroupID == action.id ? nil : action.id }
                            }
                        } else {
                            NextChip(action: action) { model.onNext?(action) }
                        }
                    }
                }
                if !offer.openActions.isEmpty {
                    FlowRows(spacing: 6) {
                        ForEach(offer.openActions) { action in NextChip(action: action) { model.onNext?(action) } }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                }
            }
        }
        .frame(width: width, alignment: .leading)
        .onHover { if $0 { model.onNextEngage?() } }
    }

    /// Which of several addresses or paths the next action gets.
    private var chooser: some View {
        HStack(spacing: 2) {
            ChromeButton(symbol: "chevron.left", help: L("next.previous")) { step(-1) }
            Text("\(offer.choiceIndex + 1)/\(offer.choices.count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            ChromeButton(symbol: "chevron.right", help: L("next.following")) { step(1) }
            Text(offer.input).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
        }
    }

    private func step(_ by: Int) {
        let count = offer.choices.count
        model.onNextChoice?(offer.choices[(offer.choiceIndex + by + count) % count])
    }

    private func change(_ edit: (inout NextOffer) -> Void) {
        guard var new = model.next else { return }
        edit(&new)
        model.next = new
        model.onRefit?()
    }
}

/// One action, small: its icon and its name.
private struct NextChip: View {
    var action: PopBarActionConfig?
    var title = ""
    var symbol = ""
    var isOpen = false
    /// Not an action: only words, without a background.
    var isQuiet = false
    let run: () -> Void
    @State private var hovering = false

    init(action: PopBarActionConfig, isOpen: Bool = false, run: @escaping () -> Void) {
        self.action = action
        self.isOpen = isOpen
        self.run = run
    }

    init(title: String, symbol: String, isQuiet: Bool, run: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.isQuiet = isQuiet
        self.run = run
    }

    var body: some View {
        Button(action: run) {
            HStack(spacing: 4) {
                if let action {
                    ActionIconView(action, size: 10)
                    Text(action.title.isEmpty ? L("popbar.action.untitled") : action.title).lineLimit(1)
                    if action.hasChildren { Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.6) }
                } else {
                    Text(title)
                    Image(systemName: symbol).font(.system(size: 8, weight: .semibold))
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(isOpen ? Color.accentColor : isQuiet ? .secondary : .primary)
            .padding(.horizontal, isQuiet ? 4 : 8)
            .frame(height: 22)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.14 : isQuiet ? 0 : 0.07))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
    }
}

/// Left to right, and on to the next row when there is no room.
private struct FlowRows: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let placed = place(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? placed.width, height: placed.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, origin) in zip(subviews, place(subviews, width: bounds.width).origins) {
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], width: CGFloat, height: CGFloat) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return (origins, widest, y + rowHeight)
    }
}
