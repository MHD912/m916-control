import SwiftUI

struct MacroPane: View {
    @Environment(\.m916Language) private var language
    @Binding var macros: [DashboardMacro]
    var eventLimit: Int
    var deviceOnline: Bool
    var perform: (DashboardAction) -> Void

    @State private var selected: DashboardMacro.ID?
    @State private var recorder = MacroRecorder()
    @State private var delayStyle = MacroDelayStyle.measured
    @State private var fixedDelay = 10
    @State private var showingDeleteConfirmation = false
    @State private var showingNameEditor = false
    @State private var renamingID: DashboardMacro.ID?
    @State private var enteredName = ""
    @FocusState private var focusedDelay: DashboardMacroEvent.ID?

    private var recording: Bool { recorder.recording != nil }

    private var selectedIndex: Int? {
        macros.firstIndex(where: { $0.id == selected }) ?? macros.indices.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DashboardCard("Macro library", icon: "command") {
                HStack {
                    if let selectedIndex {
                        Picker(language.text("Macro"), selection: Binding(
                            get: { macros[selectedIndex].id },
                            set: { selected = $0 }
                        )) {
                            ForEach(macros) { macro in
                                Text(macro.name.isEmpty ? language.text("Untitled") : macro.name).tag(macro.id)
                            }
                        }
                        .disabled(recording)
                    } else {
                        Text(language.text("Create or import a macro to assign it to a mouse button."))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 10)
                    Button {
                        editName(of: nil)
                    } label: {
                        Label(language.text("New Macro"), systemImage: "plus")
                    }
                    .disabled(recording)
                    Menu {
                        Button(language.text("Import Macro…")) { perform(.importMacros) }
                        if let selectedIndex {
                            Button(language.text("Export Macro…")) { perform(.exportMacro(macros[selectedIndex].id)) }
                            Button(language.text("Rename Macro…")) { editName(of: macros[selectedIndex]) }
                        }
                        if selectedIndex != nil {
                            Divider()
                            Button(language.text("Delete Macro…"), role: .destructive) { showingDeleteConfirmation = true }
                        }
                    } label: {
                        Label(language.text("Macro Actions"), systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(recording)
                }
            }
            if let index = selectedIndex {
                editor($macros[index])
            }
        }
        .confirmationDialog(language.text("Delete this macro?"), isPresented: $showingDeleteConfirmation) {
            Button(language.text("Delete Macro"), role: .destructive) {
                guard let index = selectedIndex else { return }
                macros.remove(at: index)
                selected = nil
            }
        }
        .sheet(isPresented: $showingNameEditor) { nameEditor }
        .onChange(of: macros.map(\.id)) { recorder.stop(saveEvents: false) }
        .onChange(of: deviceOnline) { if !deviceOnline { recorder.stop() } }
        .onDisappear { recorder.stop() }
    }

    private func editor(_ macro: Binding<DashboardMacro>) -> some View {
        let events = Binding(
            get: { recorder.recording?.events ?? macro.wrappedValue.events },
            set: { macro.wrappedValue.events = $0 }
        )
        return VStack(alignment: .leading, spacing: 16) {
            DashboardCard("Playback", icon: "repeat") {
                LabeledContent(language.text("Name")) {
                    let current = macro.wrappedValue
                    Button(current.name.isEmpty ? language.text("Untitled") : current.name) {
                        editName(of: current)
                    }
                    .buttonStyle(.link)
                }
                Picker(language.text("Repeat"), selection: macro.repeatMode) {
                    Text(language.text("Fixed count")).tag(0)
                    Text(language.text("Until this button is pressed again")).tag(253)
                    Text(language.text("While this button is held")).tag(254)
                    Text(language.text("Until any key is pressed")).tag(255)
                }
                if macro.wrappedValue.repeatMode == 0 {
                    HStack {
                        Text(language.text("Cycles"))
                        TextField(language.text("Cycles"), value: boundedNumber(macro.repeatCount, in: 1...250),
                                  format: .number.grouping(.never))
                            .labelsHidden()
                            .frame(width: 60)
                    }
                }
            }
            .disabled(recording)
            DashboardCard("Actions", icon: "list.bullet") {
                HStack {
                    Picker(language.text("Delay"), selection: $delayStyle) {
                        ForEach(MacroDelayStyle.allCases, id: \.self) { option in Text(language.text(option.rawValue)).tag(option) }
                    }
                    .disabled(recording)
                    Spacer()
                    if recording {
                        Button(language.text("Stop Recording")) { recorder.stop() }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button(language.text("Record")) { startRecording(for: macro.wrappedValue.id) }
                            .disabled(eventLimit == 0)
                    }
                }
                if delayStyle == .fixed {
                    HStack(spacing: 6) {
                        TextField(language.text("Fixed delay"), value: boundedNumber($fixedDelay, in: 10...65_535),
                                  format: .number.grouping(.never))
                            .labelsHidden()
                            .frame(width: 60)
                        Text(language.text("ms per action")).foregroundStyle(.secondary)
                    }
                    .disabled(recording)
                }
                if recording {
                    EventCapture(language.text("Input capture area"), onKey: recorder.capturesAcrossApps ? nil : { code, down, timestamp in
                        recorder.record(.init(kind: down ? .keyDown : .keyUp, value: Int(code)), at: timestamp)
                    }, onMouse: { button, down, timestamp in
                        recorder.record(.init(kind: down ? .mouseDown : .mouseUp, value: button), at: timestamp)
                    })
                    .frame(maxWidth: .infinity, minHeight: 28)
                    Text(language.text(recorder.capturesAcrossApps
                        ? "Recording keystrokes in all apps. Use the capture area for mouse buttons."
                        : "Type keys and click within the input capture area to record."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if events.wrappedValue.isEmpty {
                    Text(language.text("Record a sequence or insert individual actions."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                eventList(events)
                HStack {
                    let insertionDelay = switch delayStyle {
                    case .measured: 10
                    case .fixed: fixedDelay
                    case .none: 0
                    }
                    Menu(language.text("Insert Action")) {
                        ForEach([DashboardMacroEvent.Kind.keyDown, .keyUp]) { kind in
                            Button(language.text(kind.rawValue)) {
                                events.wrappedValue.append(.init(kind: kind, value: 4, delayAfter: insertionDelay))
                            }
                            .disabled(events.wrappedValue.count >= eventLimit)
                        }
                        Button(language.text("Delay")) {
                            if let range = DashboardMacroEvent.editorActions(in: events.wrappedValue).last {
                                focusedDelay = events.wrappedValue[range.lowerBound].id
                            }
                        }
                        .disabled(events.wrappedValue.isEmpty)
                        Divider()
                        ForEach(DashboardMacroEvent.mouseButtons, id: \.value) { button in
                            Button(language.text(button.name)) {
                                events.wrappedValue += DashboardMacroEvent.mouseClick(button.value, delay: insertionDelay)
                            }
                            .disabled(events.wrappedValue.count + 2 > eventLimit)
                        }
                    }
                    .fixedSize()
                    .disabled(recording || eventLimit == 0)
                    Spacer()
                    if eventLimit > 0 {
                        Text(language.text("%lld of %lld actions", events.wrappedValue.count, eventLimit))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .help(language.text("An inserted mouse click uses two stored actions."))
                    }
                }
            }
        }
    }

    private var nameEditor: some View {
        let error = DashboardMacro.nameError(enteredName, excluding: renamingID, in: macros)
        return VStack(alignment: .leading, spacing: 12) {
            Text(language.text(renamingID == nil ? "New Macro" : "Rename Macro"))
                .font(.headline)
            TextField(language.text("Macro name"), text: $enteredName)
                .textFieldStyle(.roundedBorder)
            if let error {
                Text(language.text(error)).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(language.text("Cancel")) { showingNameEditor = false }
                    .keyboardShortcut(.cancelAction)
                Button(language.text(renamingID == nil ? "Create Macro" : "Rename")) { saveName() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(error != nil)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func editName(of macro: DashboardMacro?) {
        renamingID = macro?.id
        enteredName = macro?.name ?? (1...(macros.count + 1))
            .map { language.text("Macro %lld", $0) }
            .first { DashboardMacro.nameError($0, excluding: nil, in: macros) == nil }
            ?? ""
        showingNameEditor = true
    }

    private func saveName() {
        guard DashboardMacro.nameError(enteredName, excluding: renamingID, in: macros) == nil else { return }
        if let renamingID {
            guard let index = macros.firstIndex(where: { $0.id == renamingID }) else {
                showingNameEditor = false
                return
            }
            macros[index].name = enteredName
        } else {
            let macro = DashboardMacro(name: enteredName)
            macros.append(macro)
            selected = macro.id
        }
        showingNameEditor = false
    }

    private func eventList(_ events: Binding<[DashboardMacroEvent]>) -> some View {
        let snapshot = events.wrappedValue
        let actions = DashboardMacroEvent.editorActions(in: snapshot)
        let rows = actions.enumerated().map { (position: $0.offset, range: $0.element, event: snapshot[$0.element.lowerBound]) }
        return ForEach(rows, id: \.event.id) { position, range, event in
            let index = range.lowerBound
            if events.wrappedValue.indices.contains(index) && events.wrappedValue[index].id == event.id {
                let row = events[index]
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(language.text(event.editableKind.rawValue))
                            .font(.callout)
                            .frame(width: 78, alignment: .leading)
                        eventValue(row)
                        if event.editableKind != .delay {
                            eventDelay(row.delayAfter, label: "Delay after", focus: event.id)
                        }
                        Spacer(minLength: 0)
                        Button {
                            DashboardMacroEvent.swapEditorActions(actions[position - 1], range, in: &events.wrappedValue)
                        } label: {
                            Image(systemName: "chevron.up")
                        }
                        .disabled(position == 0)
                        .accessibilityLabel(language.text("Move action up"))
                        Button {
                            DashboardMacroEvent.swapEditorActions(range, actions[position + 1], in: &events.wrappedValue)
                        } label: {
                            Image(systemName: "chevron.down")
                        }
                        .disabled(position == actions.count - 1)
                        .accessibilityLabel(language.text("Move action down"))
                        Button {
                            events.wrappedValue.removeSubrange(range)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .accessibilityLabel(language.text("Delete action"))
                    }
                    if range.count == 2, snapshot[index + 1].delayAfter > 0 {
                        HStack(spacing: 6) {
                            Text(language.text("Delay after pointer reset"))
                                .font(.caption).foregroundStyle(.secondary)
                            eventDelay(events[index + 1].delayAfter, label: "Delay after pointer reset",
                                       focus: snapshot[index + 1].id)
                        }
                    }
                }
                .disabled(recording)
            }
        }
    }

    private func eventDelay(_ delay: Binding<Int>, label: String, focus: DashboardMacroEvent.ID) -> some View {
        HStack(spacing: 6) {
            TextField(language.text(label), value: boundedNumber(delay, in: 0...65_535), format: .number.grouping(.never))
                .frame(width: 58)
                .help(language.text("Delay after this action in milliseconds"))
                .focused($focusedDelay, equals: focus)
            Text("ms").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func eventValue(_ event: Binding<DashboardMacroEvent>) -> some View {
        switch event.wrappedValue.editableKind {
        case .keyDown, .keyUp:
            Picker(language.text("Keyboard key"), selection: event.keyboardUsage) {
                if !KeyboardUsage.items.contains(where: { Int($0.id) == event.wrappedValue.value }) {
                    Text(language.text("Usage 0x%02X", event.wrappedValue.value))
                        .tag(event.wrappedValue.value)
                }
                ForEach(KeyboardUsage.items) { item in Text(language.text(item.label)).tag(Int(item.id)) }
            }
            .labelsHidden()
            .frame(width: 137)
        case .mouseDown, .mouseUp:
            Picker(language.text("Mouse button"), selection: event.value) {
                ForEach(DashboardMacroEvent.mouseButtons, id: \.value) { button in
                    Text(language.text(button.name)).tag(button.value)
                }
            }
            .labelsHidden()
            .frame(width: 137)
        case .move:
            HStack(spacing: 4) {
                Text("X").foregroundStyle(.secondary)
                TextField(language.text("Horizontal movement"), value: event.movementX, format: .number.grouping(.never))
                    .labelsHidden()
                    .frame(width: 48)
                Text("Y").foregroundStyle(.secondary)
                TextField(language.text("Vertical movement"), value: event.movementY, format: .number.grouping(.never))
                    .labelsHidden()
                    .frame(width: 48)
            }
            .help(language.text("Enter −127 to 127 on each axis, with at least one nonzero value."))
        case .delay:
            TextField(language.text("Delay in milliseconds"), value: boundedNumber(event.value, in: 0...65_535),
                      format: .number.grouping(.never))
                .frame(width: 58)
                .focused($focusedDelay, equals: event.wrappedValue.id)
            Text("ms").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func boundedNumber(_ value: Binding<Int>, in range: ClosedRange<Int>) -> Binding<Int> {
        Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) })
    }

    private func startRecording(for id: DashboardMacro.ID) {
        let library = $macros
        recorder.start(limit: eventLimit, delayStyle: delayStyle, fixedDelay: fixedDelay) { events in
            guard let index = library.wrappedValue.firstIndex(where: { $0.id == id }) else { return }
            library.wrappedValue[index].events = events
        }
    }
}
