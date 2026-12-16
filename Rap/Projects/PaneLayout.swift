import CoreGraphics
import Foundation

/// How a tab's panes are arranged: one pane, or a split of two parts (each
/// itself a layout) side by side or one above the other, with the share the
/// first part gets. Pure data: the tab keeps the panes, this keeps where.
indirect enum PaneLayout: Equatable {
    case pane(UUID)
    case split(id: UUID, axis: Axis, ratio: CGFloat, first: PaneLayout, second: PaneLayout)

    enum Axis: String, Codable {
        /// Side by side (split right).
        case horizontal
        /// One above the other (split down).
        case vertical
    }

    /// The panes, first to last (left to right, top to bottom).
    var paneIDs: [UUID] {
        switch self {
        case .pane(let id): [id]
        case .split(_, _, _, let a, let b): a.paneIDs + b.paneIDs
        }
    }

    func contains(_ pane: UUID) -> Bool { paneIDs.contains(pane) }

    /// `pane` split in two along `axis`: it keeps the first half, `new` takes the second.
    func splitting(_ pane: UUID, axis: Axis, new: UUID) -> PaneLayout {
        switch self {
        case .pane(let id):
            guard id == pane else { return self }
            return .split(id: UUID(), axis: axis, ratio: 0.5, first: .pane(id), second: .pane(new))
        case .split(let id, let ax, let r, let a, let b):
            return .split(id: id, axis: ax, ratio: r, first: a.splitting(pane, axis: axis, new: new),
                          second: b.splitting(pane, axis: axis, new: new))
        }
    }

    /// `pane` taken out: its sibling takes the split's place. Nil when it
    /// was the only pane.
    func removing(_ pane: UUID) -> PaneLayout? {
        switch self {
        case .pane(let id):
            return id == pane ? nil : self
        case .split(let id, let ax, let r, let a, let b):
            let na = a.removing(pane), nb = b.removing(pane)
            switch (na, nb) {
            case (nil, nil): return nil
            case (let x?, nil): return x
            case (nil, let y?): return y
            case (let x?, let y?): return .split(id: id, axis: ax, ratio: r, first: x, second: y)
            }
        }
    }

    /// The split `split`'s first part set to `ratio` of it (kept between 10 and 90%).
    func settingRatio(_ ratio: CGFloat, of split: UUID) -> PaneLayout {
        switch self {
        case .pane: return self
        case .split(let id, let ax, let r, let a, let b):
            let value = id == split ? min(0.9, max(0.1, ratio)) : r
            return .split(id: id, axis: ax, ratio: value, first: a.settingRatio(ratio, of: split),
                          second: b.settingRatio(ratio, of: split))
        }
    }

    // MARK: Geometry

    struct Divider: Equatable {
        let split: UUID
        let axis: Axis
        /// The gap between the two parts (where the pointer drags it).
        let frame: CGRect
        /// The split's whole area, to turn a drag into a ratio.
        let area: CGRect
    }

    /// Each pane's frame in `rect`, with `gap` between parts, and the dividers.
    func frames(in rect: CGRect, gap: CGFloat) -> (panes: [UUID: CGRect], dividers: [Divider]) {
        var panes: [UUID: CGRect] = [:]
        var dividers: [Divider] = []
        func walk(_ node: PaneLayout, _ r: CGRect) {
            switch node {
            case .pane(let id):
                panes[id] = r.integral
            case .split(let id, let axis, let ratio, let a, let b):
                if axis == .horizontal {
                    let w = max(0, r.width - gap)
                    let left = (w * ratio).rounded()
                    walk(a, CGRect(x: r.minX, y: r.minY, width: left, height: r.height))
                    walk(b, CGRect(x: r.minX + left + gap, y: r.minY, width: w - left, height: r.height))
                    dividers.append(Divider(split: id, axis: axis,
                                            frame: CGRect(x: r.minX + left, y: r.minY, width: gap, height: r.height), area: r))
                } else {
                    let h = max(0, r.height - gap)
                    let top = (h * ratio).rounded()
                    // Flipped coordinates: the first part on top.
                    walk(a, CGRect(x: r.minX, y: r.minY, width: r.width, height: top))
                    walk(b, CGRect(x: r.minX, y: r.minY + top + gap, width: r.width, height: h - top))
                    dividers.append(Divider(split: id, axis: axis,
                                            frame: CGRect(x: r.minX, y: r.minY + top, width: r.width, height: gap), area: r))
                }
            }
        }
        walk(self, rect)
        return (panes, dividers)
    }

    /// The pane next to `pane` in a direction (by their frames), for
    /// moving focus with the keyboard.
    func neighbour(of pane: UUID, toward direction: Direction, in rect: CGRect) -> UUID? {
        let frames = frames(in: rect, gap: 8).panes
        guard let from = frames[pane] else { return nil }
        let candidates = frames.filter { id, f in
            guard id != pane else { return false }
            switch direction {
            case .left: return f.maxX <= from.minX + 1
            case .right: return f.minX >= from.maxX - 1
            case .up: return f.maxY <= from.minY + 1
            case .down: return f.minY >= from.maxY - 1
            }
        }
        // The nearest, centre to centre.
        func distance(_ f: CGRect) -> CGFloat { hypot(f.midX - from.midX, f.midY - from.midY) }
        return candidates.min { distance($0.value) < distance($1.value) }?.key
    }

    enum Direction { case left, right, up, down }

    // MARK: Saving

    /// As saved: panes by their index in the tab's list.
    struct Saved: Codable, Equatable {
        var pane: Int?
        var axis: Axis?
        var ratio: Double?
        var parts: [Saved]?
    }

    func saved(index: (UUID) -> Int) -> Saved {
        switch self {
        case .pane(let id): Saved(pane: index(id))
        case .split(_, let axis, let ratio, let a, let b):
            Saved(axis: axis, ratio: Double(ratio), parts: [a.saved(index: index), b.saved(index: index)])
        }
    }

    init?(saved: Saved, panes: [UUID]) {
        if let i = saved.pane {
            guard panes.indices.contains(i) else { return nil }
            self = .pane(panes[i])
        } else if let axis = saved.axis, let parts = saved.parts, parts.count == 2,
                  let a = PaneLayout(saved: parts[0], panes: panes), let b = PaneLayout(saved: parts[1], panes: panes) {
            self = .split(id: UUID(), axis: axis, ratio: CGFloat(saved.ratio ?? 0.5), first: a, second: b)
        } else {
            return nil
        }
    }
}
