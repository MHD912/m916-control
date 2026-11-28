import AppKit
import SwiftUI

struct SensitivityPane: View {
    @Environment(\.m916Language) private var language
    @Binding var profile: DashboardProfile
    var pollingRates: [Int]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DashboardCard("DPI stages", icon: "scope") {
                HStack {
                    Text(language.text("Sensitivity")).foregroundStyle(.secondary)
                    Spacer()
                    Picker(language.text("Enabled Stages"), selection: $profile.stageCount) {
                        ForEach(1...max(profile.dpi.count, 1), id: \.self) { count in
                            Text(language.text(count == 1 ? "%lld stage" : "%lld stages", count)).tag(count)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: profile.stageCount) { _, stageCount in
                        profile.activeStage = min(profile.activeStage, stageCount - 1)
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    ForEach(profile.dpi.indices, id: \.self) { index in
                        dpiStage(index)
                    }
                }
                if profile.dpi.indices.contains(profile.activeStage) {
                    let activeDPI = $profile.dpi[profile.activeStage].value
                    Slider(value: activeDPI.double, in: 50...26000, step: 50) {
                        Text(language.text("Active stage sensitivity"))
                    }
                    .labelsHidden()
                    .accessibilityValue(language.text("%lld DPI", activeDPI.wrappedValue))
                    HStack {
                        Text("50 DPI")
                        Spacer()
                        Text("26,000 DPI")
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
            DashboardCard("DPI indicator", icon: "lightbulb") {
                Picker(language.text("Effect"), selection: $profile.dpiEffect) {
                    Text(language.text("Off")).tag(0)
                    Text(language.text("Steady")).tag(1)
                    Text(language.text("Blink")).tag(2)
                }
                .pickerStyle(.segmented)
                if profile.adjustsDPIBrightness {
                    DashboardSlider("Brightness", value: $profile.dpiBrightness, minimum: 1, maximum: 10)
                }
                if profile.adjustsDPISpeed {
                    DashboardSlider("Speed", value: $profile.dpiSpeed, minimum: 1, maximum: 7)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    tracking.frame(minWidth: 220)
                    power.frame(minWidth: 220)
                }
                VStack(spacing: 16) {
                    tracking
                    power
                }
            }
        }
    }

    private func dpiStage(_ index: Int) -> some View {
        let enabled = index < profile.stageCount
        let active = index == profile.activeStage
        return VStack(spacing: 8) {
            Button {
                profile.activeStage = index
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: active ? "circle.inset.filled" : "circle")
                        .imageScale(.small)
                        .accessibilityHidden(true)
                    Text(language.text("Stage %lld", index + 1))
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(active ? Color.accentColor : Color.secondary)
            .accessibilityAddTraits(active ? .isSelected : [])
            TextField(language.text("Stage %lld DPI", index + 1), value: Binding(
                get: { profile.dpi[index].value },
                set: { profile.dpi[index].value = min(26_000, max(50, Int((Double($0) / 50).rounded()) * 50)) }
            ), format: .number.grouping(.never))
            .textFieldStyle(.plain)
            .font(.system(size: 19, weight: .semibold).monospacedDigit())
            .multilineTextAlignment(.center)
            ColorPicker(
                language.text("Stage %lld color", index + 1),
                selection: $profile.dpi[index].color.swiftUIColor,
                supportsOpacity: false
            )
            .labelsHidden()
            .help(profile.dpi[index].color.hex)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(
            active ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.035),
            in: RoundedRectangle(cornerRadius: 7)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(active ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }

    private var tracking: some View {
        DashboardCard("Tracking", icon: "cursorarrow.motionlines") {
            Picker(language.text("Polling rate"), selection: Binding(
                get: { profile.displayedPollingRate },
                set: { profile.pollingRate = $0 }
            )) {
                ForEach(pollingRates, id: \.self) { rate in
                    Text("\(rate.formatted()) Hz").tag(rate)
                }
            }
            Picker(language.text("Lift-off distance"), selection: $profile.liftOff) {
                Text("1 mm").tag(1)
                Text("2 mm").tag(2)
            }
            Toggle(language.text("Motion sync"), isOn: $profile.motionSync)
            Toggle(language.text("Angle snapping"), isOn: $profile.angleSnapping)
            Toggle(language.text("Ripple control"), isOn: $profile.rippleControl)
            Picker(language.text("Debounce"), selection: $profile.debounce) {
                ForEach(0...20, id: \.self) { time in Text("\(time) ms").tag(time) }
            }
            .help(language.text("Increase debounce if a single click is registered twice."))
        }
    }

    private var power: some View {
        DashboardCard("Sensor power", icon: "bolt") {
            if profile.usesCordedSensorMode {
                LabeledContent(language.text("Mode"), value: language.text("Corded gaming"))
            } else {
                Picker(language.text("Mode"), selection: $profile.powerMode) {
                    Text(language.text("Low power")).tag(0)
                    Text(language.text("High performance")).tag(1)
                }
            }
            Toggle(language.text("Peak performance"), isOn: $profile.peakPerformanceEnabled)
                .help(language.text("Keeps the sensor at maximum performance for the selected duration."))
            Picker(language.text("Duration"), selection: $profile.peakPerformance) {
                Text(language.text("30 seconds")).tag(3)
                Text(language.text("1 minute")).tag(6)
                Text(language.text("2 minutes")).tag(12)
                Text(language.text("5 minutes")).tag(30)
                Text(language.text("10 minutes")).tag(60)
                Text(language.text("15 minutes")).tag(90)
            }
            .disabled(!profile.peakPerformanceEnabled)
        }
    }
}

struct ReceiverPane: View {
    @Environment(\.m916Language) private var language
    @Binding var light: Int
    @Binding var longRange: Bool
    var allowsLight: Bool
    var allowsLongRange: Bool
    var allowsPairing: Bool
    var pair: () -> Void

    @State private var confirmPair = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DashboardCard("4K receiver indicator", icon: "lightbulb") {
                Picker(language.text("Display"), selection: $light) {
                    Text(language.text("Connection and polling rate")).tag(1)
                    Text(language.text("Battery level")).tag(2)
                    Text(language.text("Low-battery warning only")).tag(3)
                }
                .disabled(!allowsLight)
                if !allowsLight {
                    Text(language.text("Connect the 4K receiver to change its indicator."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if light == 1 {
                    pollingIndicator
                } else if light == 2 {
                    Text(language.text("The indicator uses green for 100%, yellow for 66%, orange for 33%, and red for 0%."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if light == 3 {
                    Text(language.text("The indicator stays off and flashes red when the battery is low."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if allowsLongRange {
                DashboardCard("Wireless range", icon: "wifi") {
                    Toggle(language.text("Long distance mode"), isOn: $longRange)
                    Text(language.text("Improves resistance to interference and uses more battery."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            DashboardCard("Wireless pairing", icon: "link") {
                if allowsPairing {
                    Button(language.text("Pair Mouse…")) { confirmPair = true }
                } else {
                    Text(language.text("Plug in the receiver to pair the mouse."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .confirmationDialog(language.text("Pair this receiver?"), isPresented: $confirmPair) {
            Button(language.text("Start Pairing"), action: pair)
        } message: {
            Text(language.text("Switch the mouse to 2.4 GHz. Hold the left, right and wheel buttons together until the mouse light flashes yellow, then start pairing."))
        }
    }

    private var pollingIndicator: some View {
        let colors: [Color] = [.red, .blue, .yellow, .orange, .purple, .green]
        let rates = [125, 250, 500, 1000, 2000, 4000]
        return HStack(spacing: 13) {
            ForEach(rates.indices, id: \.self) { index in
                HStack(spacing: 4) {
                    Circle().fill(colors[index]).frame(width: 6, height: 6)
                    Text("\(rates[index].formatted()) Hz")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct DashboardSlider: View {
    @Environment(\.m916Language) private var language
    var title: String
    @Binding var value: Int
    var minimum: Int
    var maximum: Int

    init(_ title: String, value: Binding<Int>, minimum: Int, maximum: Int) {
        self.title = title
        self._value = value
        self.minimum = minimum
        self.maximum = maximum
    }

    var body: some View {
        HStack {
            Slider(value: $value.double, in: Double(minimum)...Double(maximum), step: 1) {
                Text(language.text(title)).frame(width: 65, alignment: .leading)
            }
            .accessibilityValue(language.text("%lld of %lld", value, maximum))
            Text(value.formatted())
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 20, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }
}

private extension Int {
    var double: Double {
        get { Double(self) }
        set { self = Int(newValue.rounded()) }
    }
}

private extension DashboardRGB {
    var swiftUIColor: Color {
        get { Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255) }
        set {
            guard let rgb = NSColor(newValue).usingColorSpace(.sRGB) else { return }
            r = UInt8((min(1, max(0, rgb.redComponent)) * 255).rounded())
            g = UInt8((min(1, max(0, rgb.greenComponent)) * 255).rounded())
            b = UInt8((min(1, max(0, rgb.blueComponent)) * 255).rounded())
        }
    }
}
