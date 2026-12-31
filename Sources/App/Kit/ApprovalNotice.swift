import GTCore
import UserNotifications

/// A system notification when an agent or the command line asks for the GPU.
/// macOS asks for permission the first time. Without it, the window still shows the request.
@MainActor public enum ApprovalNotice {
    public static func show(_ job: JobStatus, project: String) {
        let minutes = Duration.seconds(job.request.timeLimit).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
        let title = job.request.caller == .agent ? String(localized: "An agent asks to use the GPU") : String(localized: "The command line asks to use the GPU")
        let body = String(localized: "\(job.request.resultName) in \(project), up to \(minutes). Open Game Tools to approve or decline.")
        let name = "job-\(project)-\(job.id)"
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .badge])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            try? await center.add(UNNotificationRequest(identifier: name, content: content, trigger: nil))
        }
    }
}
