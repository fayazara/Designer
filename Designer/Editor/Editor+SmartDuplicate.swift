import CoreGraphics
import Foundation

/// What the last ⌘D made, so pressing it again after moving the copy repeats the same offset.
struct SmartDuplicate {
    /// Where the originals' bounds started.
    var sourceOrigin: CGPoint
    var copies: Set<UUID>
}

extension Editor {
    private func originOf(_ ids: [UUID]) -> CGPoint? {
        CGRect.union(ids.compactMap { document.nodes[$0]?.aabb })?.origin
    }

    /// The offset to repeat: when the selection is exactly the previous duplicate, how far it
    /// now sits from what it was copied from. Nil for an ordinary duplicate.
    func smartDuplicateDelta(for ids: [UUID]) -> CGPoint? {
        guard let last = smartDuplicate, last.copies == Set(ids),
              ids.allSatisfy({ document.nodes[$0] != nil }),
              let origin = originOf(ids) else { return nil }
        return CGPoint(x: origin.x - last.sourceOrigin.x, y: origin.y - last.sourceOrigin.y)
    }

    /// Call after duplicating, before the originals' position changes.
    func recordSmartDuplicate(originals: [UUID], copies: [UUID]) {
        // The copies were just offset; compare against where the originals still are.
        guard let origin = originOf(originals) else { smartDuplicate = nil; return }
        smartDuplicate = SmartDuplicate(sourceOrigin: origin, copies: Set(copies))
    }
}
