import CoreGraphics
import Foundation
import Testing

@Suite struct PaneLayoutTests {
    let a = UUID(), b = UUID(), c = UUID()

    @Test func splittingAndRemoving() {
        let one = PaneLayout.pane(a)
        let two = one.splitting(a, axis: .horizontal, new: b)
        #expect(two.paneIDs == [a, b])
        let three = two.splitting(b, axis: .vertical, new: c)
        #expect(three.paneIDs == [a, b, c])
        // Taking b out: c takes the lower split's place.
        let back = three.removing(b)
        #expect(back?.paneIDs == [a, c])
        #expect(PaneLayout.pane(a).removing(a) == nil)
        #expect(back?.removing(c) == .pane(a))
    }

    @Test func framesHaveTheGapAndFollowTheRatio() throws {
        let layout = PaneLayout.pane(a).splitting(a, axis: .horizontal, new: b)
        guard case .split(let id, _, _, _, _) = layout else { Issue.record("not a split"); return }
        let rect = CGRect(x: 0, y: 0, width: 808, height: 600)
        let (panes, dividers) = layout.frames(in: rect, gap: 8)
        #expect(panes[a] == CGRect(x: 0, y: 0, width: 400, height: 600))
        #expect(panes[b] == CGRect(x: 408, y: 0, width: 400, height: 600))
        #expect(dividers.first?.frame == CGRect(x: 400, y: 0, width: 8, height: 600))
        let wider = layout.settingRatio(0.75, of: id).frames(in: rect, gap: 8).panes
        #expect(wider[a]?.width == 600 && wider[b]?.width == 200)
        // Kept off the edges.
        #expect(layout.settingRatio(0.99, of: id).frames(in: rect, gap: 8).panes[b]!.width >= 80)
    }

    @Test func downPutsTheNewPaneBelow() {
        let layout = PaneLayout.pane(a).splitting(a, axis: .vertical, new: b)
        let panes = layout.frames(in: CGRect(x: 0, y: 0, width: 600, height: 408), gap: 8).panes
        #expect(panes[a]!.minY == 0 && panes[b]!.minY == 208)
    }

    @Test func neighboursByDirection() {
        // a | (b over c)
        let layout = PaneLayout.pane(a).splitting(a, axis: .horizontal, new: b).splitting(b, axis: .vertical, new: c)
        let rect = CGRect(x: 0, y: 0, width: 800, height: 600)
        #expect(layout.neighbour(of: a, toward: .right, in: rect) != nil)
        #expect(layout.neighbour(of: b, toward: .down, in: rect) == c)
        #expect(layout.neighbour(of: c, toward: .up, in: rect) == b)
        #expect(layout.neighbour(of: c, toward: .left, in: rect) == a)
        #expect(layout.neighbour(of: a, toward: .left, in: rect) == nil)
    }

    @Test func savedAndRestored() throws {
        let layout = PaneLayout.pane(a).splitting(a, axis: .horizontal, new: b).splitting(b, axis: .vertical, new: c)
        let ids = [a, b, c]
        let saved = layout.saved { ids.firstIndex(of: $0)! }
        let data = try JSONEncoder().encode(saved)
        let back = try JSONDecoder().decode(PaneLayout.Saved.self, from: data)
        let x = UUID(), y = UUID(), z = UUID()
        let restored = try #require(PaneLayout(saved: back, panes: [x, y, z]))
        #expect(restored.paneIDs == [x, y, z])
        #expect(PaneLayout(saved: PaneLayout.Saved(pane: 5), panes: [x]) == nil)
    }
}
