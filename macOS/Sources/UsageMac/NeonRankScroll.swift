import SwiftUI

/// Only scrolling and interaction with the list postpone the return. Fresh
/// speed samples and reordering the leaders must not restart the countdown.
struct NeonRankReturn {
    private var lastInteraction: ContinuousClock.Instant?

    func deadline(after seconds: Int) -> ContinuousClock.Instant? {
        lastInteraction?.advanced(by: .seconds(seconds))
    }

    mutating func scrolled(offset: Int, now: ContinuousClock.Instant = .now) {
        lastInteraction = offset > 0 ? now : nil
    }

    mutating func interacted(now: ContinuousClock.Instant = .now) {
        if lastInteraction != nil { lastInteraction = now }
    }
}

struct NeonRankScroll<Content: View>: View {
    let animated: Bool
    let inspecting: Bool
    let returnSeconds: Int
    let inspector: MenuInspector
    @ViewBuilder let content: Content
    @State private var idle = NeonRankReturn()

    // A stable target above the entire ranking survives changes of leader.
    private enum Anchor { case top }

    var body: some View {
        let target = inspecting ? nil : idle.deadline(after: returnSeconds)
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) { content }
                    .scrollTargetLayout()
                    .id(Anchor.top)
                    .onGeometryChange(for: Int.self) { geometry in
                        Int((-geometry.frame(in: .scrollView(axis: .vertical)).minY).rounded())
                    } action: { offset in
                        if inspector.selected != nil { inspector.close() }
                        idle.scrolled(offset: offset)
                    }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .scrollTargetBehavior(.viewAligned)
            .onContinuousHover { phase in
                if case .active = phase { idle.interacted() }
            }
            .onChange(of: inspecting) { idle.interacted() }
            .task(id: target) {
                guard let target else { return }
                do { try await Task.sleep(until: target, clock: .continuous) } catch { return }
                guard !Task.isCancelled, idle.deadline(after: returnSeconds) == target else { return }
                inspector.close()
                withAnimation(animated ? .easeInOut(duration: 0.32) : nil) {
                    proxy.scrollTo(Anchor.top, anchor: .top)
                }
            }
        }
    }
}
