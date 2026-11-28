import AppKit
import SwiftUI

struct M916Dashboard: View {
    @Environment(\.m916Language) private var language
    @Binding var state: DashboardState
    var perform: (DashboardAction) -> Void

    @State private var page: Page = .sensitivity
    @State private var confirmRestore = false
    @State private var showCalibration = false

    private let accent = Color(nsColor: .systemTeal)

    private enum Page: String, Identifiable, CaseIterable {
        case sensitivity = "Sensitivity"
        case buttons = "Buttons"
        case macros = "Macros"
        case receiver = "Receiver"
        case device = "Device"

        var id: Self { self }

        var symbol: String {
            switch self {
            case .sensitivity: "scope"
            case .buttons: "computermouse"
            case .macros: "command"
            case .receiver: "antenna.radiowaves.left.and.right"
            case .device: "info.circle"
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                header
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if let error = state.error {
                            statusBanner(error, icon: "exclamationmark.circle", color: .orange)
                            if state.needsInputMonitoring {
                                Button(language.text("Open Input Monitoring Settings")) { perform(.inputMonitoring) }
                            }
                        } else if !state.loaded && page != .device {
                            statusBanner(state.deviceStatus, icon: "cable.connector", color: accent)
                        }
                        content
                    }
                    .padding(24)
                    .frame(maxWidth: 1_000)
                    .frame(maxWidth: .infinity)
                }
                Divider()
                footer
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 760, minHeight: 550)
        .tint(accent)
        .confirmationDialog(language.text("Restore factory settings?"), isPresented: $confirmRestore) {
            Button(language.text("Restore Factory Settings"), role: .destructive) { perform(.restore) }
        } message: {
            Text(language.text(state.canPair
                ? "This backs up the mouse, restores its factory settings, and enables long-distance mode on the receiver."
                : "This backs up the mouse before restoring its factory settings."))
        }
        .sheet(isPresented: $showCalibration) {
            CalibrationSheet()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 11) {
                Image(systemName: "computermouse.fill")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 36, height: 36)
                    .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("M916 Pro 4K")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Redragon")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 4) {
                ForEach(Page.allCases) { item in
                    Button {
                        page = item
                    } label: {
                        Label(language.text(item.rawValue), systemImage: item.symbol)
                            .labelStyle(.titleAndIcon)
                            .font(.system(size: 13, weight: page == item ? .semibold : .regular))
                            .foregroundStyle(page == item ? accent : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .background {
                                if page == item {
                                    RoundedRectangle(cornerRadius: 7).fill(accent.opacity(0.13))
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(page == item ? .isSelected : [])
                }
            }
            Spacer(minLength: 0)
            connectionCard
        }
        .padding(.horizontal, 16)
        .padding(.top, 24)
        .padding(.bottom, 16)
        .frame(width: 183)
        .background(.regularMaterial)
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Circle()
                    .fill(state.loaded ? Color(nsColor: .systemGreen) : Color.secondary.opacity(0.65))
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(language.text(state.loaded ? "Mouse online" : "Mouse offline"))
                    .font(.system(size: 12, weight: .semibold))
            }
            if let device = state.devices.first(where: { $0.id == state.selectedDevice }) {
                Text(language.text(device.connection)).font(.caption).foregroundStyle(.secondary)
            }
            if let battery = state.batteryPercent {
                let level = min(100, max(0, battery))
                HStack(spacing: 8) {
                    ProgressView(value: Double(level), total: 100)
                        .tint(state.batteryCharging ? .green : accent)
                        .accessibilityLabel(language.text("Mouse battery"))
                        .accessibilityValue(language.text("%lld percent", level))
                    Text((Double(level) / 100).formatted(.percent.precision(.fractionLength(0)).locale(language.locale)))
                        .font(.caption.monospacedDigit())
                        .accessibilityHidden(true)
                }
                Text(language.text(state.batteryCharging ? "Charging" : "Battery"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(language.text(page.rawValue)).font(.system(size: 25, weight: .semibold))
            Spacer()
            if state.profileOptions.count > 1 {
                Picker(language.text("Profile"), selection: Binding(
                    get: { state.activeProfile },
                    set: { if $0 != state.activeProfile { perform(.setProfile($0)) } }
                )) {
                    ForEach(state.profileOptions, id: \.self) { index in
                        Text(language.text("Profile %lld", index + 1)).tag(index)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(!state.loaded || state.busy || state.dirty)
            }
            Menu {
                Button(language.text("Import Profile…")) { perform(.importProfile) }
                Button(language.text("Export Profile…")) { perform(.exportProfile) }
                    .disabled(!state.loaded)
                if state.canRestore {
                    Divider()
                    Button(language.text("Restore Factory Settings…")) { confirmRestore = true }
                }
            } label: {
                Label(language.text("Profile Actions"), systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(state.busy)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 17)
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case .sensitivity:
            SensitivityPane(profile: profile, pollingRates: state.pollingRates)
                .disabled(!state.loaded || state.busy)
        case .buttons:
            ButtonPane(assignments: profile.bindings, macros: state.macros)
                .disabled(!state.loaded || state.busy)
        case .macros:
            MacroPane(
                macros: Binding(get: { state.macros }, set: { macros in
                    state.editMacroLibrary(macros)
                }),
                eventLimit: state.macroEventLimit,
                deviceOnline: state.loaded,
                perform: perform
            )
            .disabled(!state.loaded || state.busy)
        case .receiver:
            ReceiverPane(
                longRange: profile.longRange,
                allowsLongRange: state.canSetLongRange,
                allowsPairing: state.canPair,
                pair: { perform(.pair) }
            )
            .disabled(state.busy)
        case .device:
            devicePane
        }
    }

    var profile: Binding<DashboardProfile> {
        Binding(get: { state.profile }, set: { newProfile in
            var editedState = state
            editedState.profile = newProfile
            editedState.dirty = true
            state = editedState
        })
    }

    private var devicePane: some View {
        VStack(alignment: .leading, spacing: 16) {
            DashboardCard("Connection", icon: "cable.connector") {
                if state.devices.isEmpty {
                    Text(language.text(state.deviceStatus)).foregroundStyle(.secondary)
                } else {
                    Picker(language.text("Device"), selection: Binding(
                        get: { state.selectedDevice },
                        set: { if let id = $0 { perform(.connect(id)) } }
                    )) {
                        if state.selectedDevice == nil {
                            Text(language.text("Select a device")).tag(String?.none)
                        }
                        ForEach(state.devices) { device in
                            Text("\(device.name) · \(language.text(device.connection))").tag(Optional(device.id))
                        }
                    }
                    Text(language.text(state.deviceStatus)).font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button(language.text("Scan for Devices")) { perform(.rescan) }
                    if state.loaded { Button(language.text("Back Up Settings…")) { perform(.backup) } }
                }
            }
            DashboardCard("Firmware", icon: "cpu") {
                LabeledContent(language.text("Mouse"), value: state.firmware ?? language.text("Unavailable"))
                LabeledContent(language.text("Receiver"), value: state.receiverFirmware ?? language.text("Unavailable"))
            }
            if state.canCalibrate {
                DashboardCard("Surface calibration", icon: "scope") {
                    Text(language.text("Calibrate the sensor for your mouse pad. Keep moving the mouse until calibration completes."))
                        .foregroundStyle(.secondary)
                    Button(language.text("Start Calibration")) { showCalibration = true }
                }
            }
        }
        .disabled(state.busy)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if state.busy {
                ProgressView().controlSize(.small)
            }
            Text(language.text(!state.busy && state.dirty ? "Unapplied settings" : state.deviceStatus))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityLabel(state.busy
                    ? language.text("Working. %@", language.text(state.deviceStatus))
                    : language.text(state.dirty ? "Unapplied settings" : state.deviceStatus))
            Spacer()
            if state.waitingForPairing {
                Button(language.text("Stop Waiting")) { perform(.stopPairingWait) }
                    .keyboardShortcut(.cancelAction)
            }
            Button(language.text("Reload")) { perform(.reload) }
                .disabled(state.selectedDevice == nil || state.busy)
            Button(language.text("Apply to Mouse")) { perform(.apply) }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(state.busy || !state.loaded || !state.dirty)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }

    private func statusBanner(_ message: String, icon: String, color: Color) -> some View {
        Label {
            Text(language.text(message)).font(.callout)
        } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct DashboardCard<Content: View>: View {
    @Environment(\.m916Language) private var language
    var title: String
    var icon: String
    @ViewBuilder var content: Content

    init(_ title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(language.text(title), systemImage: icon)
                .font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}
