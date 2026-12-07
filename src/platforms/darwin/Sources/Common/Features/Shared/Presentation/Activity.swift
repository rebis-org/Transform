import Substrate

#if canImport(ActivityKit) && !canImport(AppKit)
    import Activity
    import ActivityKit

    @MainActor
    public enum TaskActivityCenter {
        private static var hadRunningTasks = false
        private static var endTask: Task<Void, Never>?

        public static func sync(with tasks: [TaskProgressSnapshot]) async {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                endTask?.cancel()
                endTask = nil
                hadRunningTasks = false
                for activity in Activity<TaskActivityAttributes>.activities {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
                return
            }

            let running = tasks.filter { $0.phase == .running }
            let state = TaskActivityAttributes.ContentState(for: running)

            if running.isEmpty {
                guard hadRunningTasks, Activity<TaskActivityAttributes>.activities.first != nil else {
                    hadRunningTasks = false
                    return
                }

                hadRunningTasks = false
                endTask?.cancel()
                for activity in Activity<TaskActivityAttributes>.activities {
                    await activity.update(ActivityContent(state: state, staleDate: nil))
                }

                endTask = OwnedTask.run {
                    do {
                        try await Task.sleep(nanoseconds: 2_500_000_000)
                    } catch {
                        return
                    }
                    for current in Activity<TaskActivityAttributes>.activities {
                        await current.end(nil, dismissalPolicy: .immediate)
                    }
                }
                return
            }

            endTask?.cancel()
            endTask = nil
            hadRunningTasks = true
            if Activity<TaskActivityAttributes>.activities.first != nil {
                for activity in Activity<TaskActivityAttributes>.activities {
                    await activity.update(ActivityContent(state: state, staleDate: nil))
                }
            } else {
                let attributes = TaskActivityAttributes()
                _ = try? Activity.request(
                    attributes: attributes,
                    content: ActivityContent(state: state, staleDate: nil),
                    pushType: nil,
                )
            }
        }
    }

    extension TaskActivityAttributes.ContentState {
        init(for running: [TaskProgressSnapshot]) {
            let fractions = running.compactMap(\.fractionCompleted)
            let aggregate = fractions.isEmpty ? nil : fractions.reduce(0, +) / Double(fractions.count)
            self.init(
                title: running.first?.title ?? "",
                status: running.first?.detail ?? "",
                progress: aggregate,
                runningCount: running.count,
            )
        }
    }
#endif
