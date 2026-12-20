import SwiftUI

/// A planner job as it runs: what it's for, a status line ("Working · Updated 2 min ago"), and its
/// steps with a check, a spinner or an empty ring, each with a one-line result.
struct JobCard: View {
    let job: AskMessage
    var compact = false
    @State private var showSteps = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if compact { Text(job.goal).font(.subheadline).foregroundStyle(Color.secondary).lineLimit(3) }
            HStack(spacing: 4) {
                Text(statusText).foregroundStyle(statusColor).fontWeight(.medium)
                Text("·").foregroundStyle(.tertiary)
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text("Updated \(job.updated, format: .relative(presentation: .named))").foregroundStyle(Color.secondary)
                }
            }
            .font(.caption)
            DisclosureGroup(isExpanded: $showSteps) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(job.steps.enumerated()), id: \.element.id) { i, s in
                        StepRow(step: s, last: i == job.steps.count - 1)
                    }
                }
                .padding(.top, 6)
            } label: {
                Text(showSteps ? "Hide steps" : "Show \(job.steps.count) step\(job.steps.count == 1 ? "" : "s")").font(.subheadline).foregroundStyle(Color.secondary)
            }
            .tint(.secondary)
        }
        .animation(.snappy, value: job.steps)
        .onAppear { if !job.isActive { showSteps = !compact && job.status == "failed" } }
        .onChange(of: job.status) { _, s in if s == "done" { withAnimation { showSteps = false } } }
    }

    private var statusText: String {
        switch job.status {
        case "queued": return "Waiting"
        case "working": return "Working"
        case "failed": return "Couldn't finish"
        default: return job.proposals.isEmpty ? "Done" : "Ready · \(job.proposals.count) to review"
        }
    }
    private var statusColor: Color {
        switch job.status {
        case "failed": return .red
        case "done": return .green
        default: return .accentColor
        }
    }
}

struct StepRow: View {
    let step: JobStep
    let last: Bool
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                icon.frame(width: 20, height: 20)
                if !last { Rectangle().fill(.quaternary).frame(width: 1.5).frame(maxHeight: .infinity) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).font(.subheadline.weight(step.state == .running ? .semibold : .regular))
                    .foregroundStyle(step.state == .pending ? Color.secondary : Color.primary)
                if !step.detail.isEmpty {
                    Text(step.detail).font(.caption).foregroundStyle(step.state == .failed ? Color.red : Color.secondary)
                        .contentTransition(.opacity)
                }
            }
            .padding(.bottom, last ? 0 : 14)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(step.title), \(stateLabel). \(step.detail)")
    }

    @ViewBuilder private var icon: some View {
        switch step.state {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.secondary)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
        case .running: ProgressView().controlSize(.small)
        case .pending: Image(systemName: "circle.dotted").foregroundStyle(.tertiary)
        }
    }
    private var stateLabel: String {
        switch step.state { case .done: "done"; case .failed: "didn't work"; case .running: "in progress"; case .pending: "not started" }
    }
}

/// Plan tab: the planner jobs started from here, still running or just finished.
struct BackgroundJobsSection: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        if let chat = app.chat, !chat.backgroundJobs.isEmpty {
            Section {
                ForEach(chat.backgroundJobs) { job in
                    VStack(alignment: .leading, spacing: 10) {
                        JobCard(job: job, compact: true)
                        if job.status == "done" || job.status == "failed" {
                            HStack {
                                if job.status == "done" {
                                    Button(job.proposals.isEmpty ? "Read the answer" : "Review and add") { app.tab = .ask }
                                        .buttonStyle(.borderedProminent).controlSize(.small)
                                }
                                Button("Put away") { withAnimation { chat.dismiss(job.id) } }.buttonStyle(.bordered).controlSize(.small)
                            }
                        }
                    }
                    .swipeActions { if !job.isActive { Button("Put away") { chat.dismiss(job.id) } } }
                }
            } header: { Label("In the background", systemImage: "sparkles") }
        }
    }
}
