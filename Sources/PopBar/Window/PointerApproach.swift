import AppKit

/// Tells when the pointer sets out for the popup.
///
/// Most texts are selected to be copied, or for no reason at all: the pointer
/// stays where it is, or goes elsewhere. Whoever wants the popup has to bring
/// the pointer to it. That is the moment to ask Jev: early enough for the answer
/// to be there on arrival, and nothing is sent for all the other selections.
///
/// The pointer's place is looked at 30 times a second, and only while there is
/// something to ask. Events would not do: over the ring's hollow centre they go
/// to our own window, beside the bar to the app below. Main thread only.
final class PointerApproach {

    /// The decision by itself, a place at a time.
    struct Path {
        private var start: CGPoint?
        private var farthest: CGFloat = 0

        /// Whether the pointer, now at `point`, is on its way to `frame`.
        ///
        ///     it began outside → it came nearer by 10 points, or half the way
        ///     it began inside (the ring opens around it) → it left where it was
        mutating func isComing(at point: CGPoint, to frame: CGRect) -> Bool {
            let gap = hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY))
            guard let start else {
                start = point
                farthest = gap
                return false
            }
            guard farthest > 0 else { return hypot(point.x - start.x, point.y - start.y) >= 10 }
            farthest = max(farthest, gap)
            return gap == 0 || farthest - gap >= max(min(10, farthest / 2), 3)
        }
    }

    private var timer: Timer?

    /// `frame`: where the popup is; nil while it is not on the screen.
    func watch(_ frame: @escaping () -> CGRect?, then: @escaping () -> Void) {
        stop()
        var path = Path(), wasThere = false
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let frame = frame() else {
                if wasThere { self?.stop() }
                return
            }
            wasThere = true
            guard path.isComing(at: NSEvent.mouseLocation, to: frame) else { return }
            self?.stop()
            then()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    deinit { timer?.invalidate() }
}
