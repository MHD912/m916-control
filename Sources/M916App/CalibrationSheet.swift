import SwiftUI

struct CalibrationSheet: View {
    @Environment(\.m916Language) private var language
    @Environment(\.dismiss) private var dismiss
    @State private var state = Phase.ready
    @State private var retried = false

    private enum Phase {
        case ready, moving, passed, failed
    }

    var body: some View {
        VStack(spacing: 18) {
            Text(language.text("Surface calibration"))
                .font(.title2.bold())
            switch state {
            case .ready:
                Text(language.text("Move the mouse across the pad and follow the arrow."))
            case .moving:
                Image(systemName: "arrow.left.and.right")
                    .font(.system(size: 34))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel(language.text("Mouse motion"))
                ProgressView(language.text("Calibrating…"))
            case .passed:
                Label(language.text("Calibration passed"), systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
            case .failed:
                Label(language.text("Calibration failed"), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
            }

            HStack {
                Button(language.text("Back")) { dismiss() }
                if state == .ready || state == .failed {
                    Button(language.text(state == .ready ? "Start Calibration" : "Retry")) {
                        state = .moving
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(28)
        .frame(width: 410, height: 230)
        .task(id: state) {
            guard state == .moving else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                // The original dialog drives both results with its timer alone.
                state = retried ? .passed : .failed
                retried = true
            } catch is CancellationError {
            } catch {
                state = .failed
            }
        }
    }
}
