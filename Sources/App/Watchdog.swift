import Foundation

/// Ends the app if it stops responding while the overlay is up, which brings the real desktop back.
final class Watchdog {
    private let queue = DispatchQueue(label: "watchdog")
    private let timer: DispatchSourceTimer
    private var missed = 0

    init(limit: Int = 6) {
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            missed += 1
            if missed > limit { _exit(1) }
            DispatchQueue.main.async { [weak self] in self?.queue.async { self?.missed = 0 } }
        }
        timer.resume()
    }

    deinit { timer.cancel() }
}
