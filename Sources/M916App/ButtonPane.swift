import SwiftUI

struct ButtonPane: View {
    @Environment(\.m916Language) private var language
    @Binding var assignments: [DashboardAssignment]
    var macros: [DashboardMacro]

    private let names = ["Left click", "Right click", "Wheel click", "Back", "Forward"]
    private let symbols = ["1.circle", "2.circle", "3.circle", "4.circle", "5.circle"]

    var body: some View {
        DashboardCard("Button assignments", icon: "computermouse") {
            ForEach(assignments.indices.prefix(names.count), id: \.self) { index in
                assignmentEditor(index: index, assignment: $assignments[index])
                if index + 1 < min(names.count, assignments.count) { Divider() }
            }
            if !DashboardAssignment.hasLeftClick(in: assignments) {
                Label(language.text("Assign Left Click to at least one button."), systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func assignmentEditor(index: Int, assignment: Binding<DashboardAssignment>) -> some View {
        let mapping = assignment.wrappedValue
        let isProtected = DashboardAssignment.protectsLeftClick(at: index, in: assignments)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(language.text(names[index]), systemImage: symbols[index])
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                if isProtected {
                    Image(systemName: "lock")
                        .foregroundStyle(.secondary)
                        .help(language.text("Assign Left Click to another button to change this one."))
                        .accessibilityLabel(language.text("Assign Left Click to another button to change this one."))
                }
                Menu {
                    ForEach(AssignmentChoice.groups, id: \.title) { group in
                        Menu(language.text(group.title)) {
                            ForEach(group.choices) { choice in
                                Button(choice.label(in: language)) {
                                    assignment.wrappedValue = .init(kind: choice.kind, value: choice.value)
                                }
                            }
                        }
                    }
                    Button(language.text("Polling Rate Switch")) {
                        assignment.wrappedValue = .init(kind: 7, value: 0)
                    }
                    Button(language.text("Rapid Fire")) {
                        if assignment.wrappedValue.kind != 4 {
                            assignment.wrappedValue = .rapidFire
                        }
                    }
                    Button(language.text("Keyboard Shortcut")) {
                        assignment.wrappedValue = .init(kind: 5, value: 0)
                    }
                    Menu(language.text("Macro")) {
                        ForEach(macros) { macro in
                            Button(macro.name) {
                                assignment.wrappedValue = .init(kind: 6, value: 0, macroID: macro.id)
                            }
                        }
                    }
                    .disabled(macros.isEmpty)
                    Divider()
                    Button(language.text("Disabled")) {
                        assignment.wrappedValue = .init(kind: 0, value: 0)
                    }
                } label: {
                    Text(label(for: mapping))
                }
                .fixedSize()
                .disabled(isProtected)
                .accessibilityLabel(language.text("Assign %@", language.text(names[index])))
                .accessibilityValue(label(for: mapping))
            }
            if mapping.kind == 5 && mapping.value == 0 {
                ShortcutEditor(usages: assignment.shortcut)
            }
            if mapping.kind == 4 {
                HStack {
                    Picker(language.text("Clicks"), selection: Binding(
                        get: { Int(assignment.wrappedValue.value >> 8) },
                        set: { assignment.wrappedValue.value = UInt16($0 << 8) | (assignment.wrappedValue.value & 0xff) }
                    )) {
                        Text(language.text("While held")).tag(0)
                        ForEach(1...3, id: \.self) { count in Text(count.formatted()).tag(count) }
                    }
                    Spacer()
                    Text(language.text("Interval"))
                    TextField(language.text("Interval in milliseconds"), value: Binding(
                        get: { Int(assignment.wrappedValue.value & 0xff) },
                        set: {
                            let interval = UInt16(min(255, max(10, $0)))
                            assignment.wrappedValue.value = (assignment.wrappedValue.value & 0xff00) | interval
                        }
                    ), format: .number.grouping(.never))
                    .labelsHidden()
                    .frame(width: 56)
                    Text("ms").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func label(for mapping: DashboardAssignment) -> String {
        if let choice = AssignmentChoice.groups.lazy.flatMap(\.choices).first(where: {
            $0.kind == mapping.kind && $0.value == mapping.value
        }) {
            return choice.label(in: language)
        }
        switch mapping.kind {
        case 0: return language.text("Disabled")
        case 4: return language.text("Rapid Fire")
        case 5 where mapping.value == 0: return language.text("Keyboard Shortcut")
        case 6: return macros.first(where: { $0.id == mapping.macroID })?.name ?? language.text("Macro")
        case 7: return language.text("Polling Rate Switch")
        default: return language.text("Stored action %02X · %04X", mapping.kind, mapping.value)
        }
    }
}

private struct ShortcutEditor: View {
    @Environment(\.m916Language) private var language
    @Binding var usages: [UInt8]
    @State private var capture = false

    var body: some View {
        HStack {
            Text(usages.isEmpty ? language.text("Up to three keys") : usages.map { language.text(KeyboardUsage.label($0)) }.joined(separator: " + "))
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
            Spacer()
            if capture {
                EventCapture(language.text("Press a key"), onKey: { code, down, _ in
                    guard down else { return }
                    if !usages.contains(code) { usages.append(code) }
                    if usages.count >= 3 { capture = false }
                })
                Button(language.text("Done")) { capture = false }
            } else {
                Button(language.text("Record Shortcut")) {
                    usages = []
                    capture = true
                }
            }
        }
    }
}

private struct AssignmentChoice: Identifiable {
    var label: String
    var kind: UInt8
    var value: UInt16

    var id: UInt32 { (UInt32(kind) << 16) | UInt32(value) }

    func label(in language: M916Language) -> String {
        if kind == 0x0a {
            return language.text(label, (Int(value) + 1) * 50)
        }
        return language.text(label)
    }

    private static func choices(_ kind: UInt8, _ values: [(String, UInt16)]) -> [Self] {
        values.map { AssignmentChoice(label: $0.0, kind: kind, value: $0.1) }
    }

    static let groups: [(title: String, choices: [Self])] = [
        ("Mouse", choices(1, [
            ("Left Click", 1), ("Right Click", 2), ("Wheel Click", 4), ("Back", 8), ("Forward", 16)
        ]) + choices(0x0b, [("Scroll Up", 1), ("Scroll Down", 2)]) +
            choices(3, [("Scroll Left", 1), ("Scroll Right", 2)])),
        ("Sensitivity", choices(2, [("Cycle DPI", 1), ("Increase DPI", 2), ("Decrease DPI", 3)]) +
            choices(0x0a, (1...12).map { ("Lock to %lld DPI", UInt16($0 * 2 - 1)) })),
        ("Media and system", choices(5, [
            ("Media Player", 0x0183), ("Play / Pause", 0x00cd), ("Next Track", 0x00b5),
            ("Previous Track", 0x00b6), ("Stop Playback", 0x00b7), ("Mute", 0x00e2),
            ("Volume Up", 0x00e9), ("Volume Down", 0x00ea), ("Email", 0x018a),
            ("Calculator", 0x0192), ("File Browser", 0x0194), ("Browser Home", 0x0223),
            ("Search", 0x0221), ("Browser Forward", 0x0225), ("Browser Back", 0x0224),
            ("Stop Loading", 0x0226), ("Refresh", 0x0227), ("Favorites", 0x022a)
        ]))
    ]
}
