import SwiftUI

/// Keep each heading on one line when it fits, without hiding metadata when narrow.
struct PanelHeader: View, Equatable {
    let title: String
    let subtitle: String
    let facts: [PanelFact]
    var symbol: String?
    var source: MeterAgent?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                titleLabel.fixedSize()
                ForEach(facts) { PanelFactBadge(fact: $0).equatable().fixedSize() }
                if !subtitle.isEmpty {
                    Spacer(minLength: 8)
                    subtitleLabel.fixedSize()
                }
            }
            PanelFactsLayout {
                titleLabel
                ForEach(facts) { PanelFactBadge(fact: $0).equatable() }
                if !subtitle.isEmpty { subtitleLabel }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var titleLabel: some View {
        DashboardTitle(text: title, symbol: symbol, source: source)
    }
    private var subtitleLabel: some View {
        Text(subtitle).font(.caption).foregroundStyle(DashboardTheme.muted)
    }
}
