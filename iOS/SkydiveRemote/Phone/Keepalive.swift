import BackgroundTasks
import UIKit

/// Keeps a task going while another app is in front. iOS shows it to the person
/// and can end it; either way of ending it stops the task.
@MainActor final class Keepalive {
    private var task: BGContinuedProcessingTask?
    private var spare = UIBackgroundTaskIdentifier.invalid
    private var beat: Task<Void, Never>?
    private var title = "", step = ""
    private var done: Int64 = 0
    private var ended: (() -> Void)?

    func begin(_ request: String, ended: @escaping () -> Void) {
        finish(true)
        self.ended = ended
        title = Page.short(request, 60)
        step = "Starting"
        done = 0
        spare = UIApplication.shared.beginBackgroundTask { [weak self] in
            guard let self else { return }
            if self.task == nil { self.ended?() }
            self.dropSpare()
        }
        // A new name each time, because iOS allows each to be registered only once.
        let name = (Bundle.main.bundleIdentifier ?? "") + ".task." + UUID().uuidString
        BGTaskScheduler.shared.register(forTaskWithIdentifier: name, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let task = task as? BGContinuedProcessingTask, self.ended != nil else { return task.setTaskCompleted(success: true) }
                self.task = task
                task.progress.totalUnitCount = 1000
                task.expirationHandler = { Task { @MainActor in self.ended?() } }
                self.show()
            }
        }
        let request = BGContinuedProcessingTaskRequest(identifier: name, title: title, subtitle: step)
        request.strategy = .fail
        try? BGTaskScheduler.shared.submit(request)
        beat = Task { [weak self] in
            // iOS ends tasks that look stuck, and one that waits for a yes would.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled else { return }
                self.show()
            }
        }
    }

    func step(_ text: String) {
        step = Page.short(text, 60)
        show()
    }
    /// Always moves, and never reaches the end by itself.
    private func show() {
        done += max(1, (1000 - done) / 60)
        guard let task else { return }
        task.progress.completedUnitCount = min(done, 990)
        task.updateTitle(title, subtitle: step)
    }

    func finish(_ success: Bool) {
        beat?.cancel(); beat = nil
        ended = nil
        task?.setTaskCompleted(success: success); task = nil
        dropSpare()
    }
    private func dropSpare() {
        guard spare != .invalid else { return }
        UIApplication.shared.endBackgroundTask(spare)
        spare = .invalid
    }
}
