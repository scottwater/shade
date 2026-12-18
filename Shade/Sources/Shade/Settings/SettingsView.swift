import SwiftUI
import ServiceManagement
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let toggleTerminal = Self("toggleTerminal", default: .init(.space, modifiers: .option))
    static let nextTab = Self("nextTab", default: .init(.rightBracket, modifiers: [.command, .shift]))
    static let previousTab = Self("previousTab", default: .init(.leftBracket, modifiers: [.command, .shift]))
}

struct SettingsView: View {
    @ObservedObject var windowController: WindowController
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @AppStorage("confirmOnQuit") private var confirmOnQuit: Bool = false
    @AppStorage("restoreTabsOnLaunch") private var restoreTabsOnLaunch: Bool = true
    @AppStorage("disableAnimation") private var disableAnimation: Bool = false
    @AppStorage(GhosttyApp.copyOnSelectKey) private var copyOnSelect: Bool = GhosttyApp.copyOnSelectDefault
    @AppStorage("shellPath") private var shellPath: String = ""
    @State private var customShellPath: String = ""
    @State private var isCustomShell: Bool = false
    @State private var shellTestResult: ShellTestResult?
    @FocusState private var shellFieldFocused: Bool

    private enum ShellTestResult {
        case ok, notFound, notExecutable
    }

    private static let knownShells = [
        "/bin/zsh",
        "/bin/bash",
        "/bin/sh",
        "/usr/local/bin/fish",
        "/opt/homebrew/bin/fish",
        "/usr/local/bin/zsh",
        "/opt/homebrew/bin/zsh",
        "/usr/local/bin/bash",
        "/opt/homebrew/bin/bash",
    ]

    private var availableShells: [String] {
        Self.knownShells.filter { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Settings")
                    .font(.title2.bold())

                GroupBox("General") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Toggle("Launch at login", isOn: $launchAtLogin)
                                .onChange(of: launchAtLogin) {
                                    do {
                                        if launchAtLogin {
                                            try SMAppService.mainApp.register()
                                        } else {
                                            try SMAppService.mainApp.unregister()
                                        }
                                    } catch {
                                        launchAtLogin = SMAppService.mainApp.status == .enabled
                                    }
                                }
                            Spacer()
                        }
                        HStack {
                            Toggle("Always confirm before quitting", isOn: $confirmOnQuit)
                                .help("Shade always asks before closing or quitting a busy session. A session counts as busy unless Ghostty can tell its shell is idle at a prompt, which needs Ghostty's shell integration; without it, every live shell counts as busy. Shade includes Ghostty's shell integration, so it loads for supported shells unless your Ghostty config turns it off. Turn this on to be asked even when every shell is idle.")
                            Spacer()
                        }
                        HStack {
                            Toggle("Restore tabs on launch", isOn: $restoreTabsOnLaunch)
                            Spacer()
                        }
                        HStack {
                            Toggle("Disable animation", isOn: $disableAnimation)
                            Spacer()
                        }
                        HStack {
                            Toggle("Copy highlighted text to clipboard", isOn: $copyOnSelect)
                                .help("Automatically copy selected terminal text to the clipboard. Overrides copy-on-select in your Ghostty config.")
                                .onChange(of: copyOnSelect) {
                                    GhosttyApp.shared.reloadConfig()
                                }
                            Spacer()
                        }
                    }
                    .padding(8)
                }

                GroupBox("Shell") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Picker("Shell path:", selection: Binding(
                                get: {
                                    if isCustomShell { return "__custom__" }
                                    let current = shellPath.isEmpty ? "auto" : shellPath
                                    if current == "auto" { return "auto" }
                                    if availableShells.contains(current) { return current }
                                    return "__custom__"
                                },
                                set: { newValue in
                                    if newValue == "__custom__" {
                                        isCustomShell = true
                                        customShellPath = shellPath
                                    } else if newValue == "auto" {
                                        isCustomShell = false
                                        shellPath = ""
                                    } else {
                                        isCustomShell = false
                                        shellPath = newValue
                                    }
                                }
                            )) {
                                Text("Auto ($SHELL)").tag("auto")
                                ForEach(availableShells, id: \.self) { path in
                                    Text(path).tag(path)
                                }
                                Divider()
                                Text("Custom...").tag("__custom__")
                            }
                            Spacer()
                        }

                        if isCustomShell {
                            HStack {
                                TextField("Path to shell or command", text: Binding(
                                    get: { customShellPath },
                                    set: { customShellPath = $0; shellTestResult = nil }
                                ))
                                    .textFieldStyle(.roundedBorder)
                                    .focused($shellFieldFocused)
                                    .onSubmit { testAndApplyShell() }
                                    .onChange(of: shellFieldFocused) {
                                        if !shellFieldFocused && !customShellPath.isEmpty {
                                            testAndApplyShell()
                                        }
                                    }
                                Button("Test") { testAndApplyShell() }
                                    .buttonStyle(.bordered)
                            }

                            if let result = shellTestResult {
                                HStack(spacing: 4) {
                                    switch result {
                                    case .ok:
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(.green)
                                        Text("Valid executable — applied.")
                                    case .notFound:
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundColor(.red)
                                        Text("File not found.")
                                    case .notExecutable:
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundColor(.red)
                                        Text("Not executable.")
                                    }
                                }
                                .font(.caption)
                                .foregroundColor(.secondary)
                            }
                        }

                        Text("Changes apply to new tabs only.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(8)
                }
                .onAppear {
                    let current = shellPath
                    if !current.isEmpty && current != "auto" && !availableShells.contains(current) {
                        isCustomShell = true
                        customShellPath = current
                    }
                }

                GroupBox("Terminal Appearance") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Fonts, colors, opacity and themes are configured via Ghostty config.")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        HStack(spacing: 12) {
                            Button("Open Config") {
                                GhosttyApp.shared.openConfig()
                            }
                            .buttonStyle(.bordered)

                            Button("Reload Config") {
                                GhosttyApp.shared.reloadConfig()
                            }
                            .buttonStyle(.bordered)

                            Spacer()
                        }
                    }
                    .padding(8)
                }

                GroupBox("Keyboard") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            KeyboardShortcuts.Recorder("Toggle Terminal:", name: .toggleTerminal)
                            Spacer()
                        }
                        HStack {
                            KeyboardShortcuts.Recorder("Next Tab:", name: .nextTab)
                            Spacer()
                        }
                        HStack {
                            KeyboardShortcuts.Recorder("Previous Tab:", name: .previousTab)
                            Spacer()
                        }
                        Text("Ctrl+Tab and ⌘1-9 are always available.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(8)
                }

                GroupBox("Size") {
                    VStack(alignment: .leading, spacing: 8) {
                        PercentField(
                            label: "Width:",
                            value: windowController.widthPercent,
                            commit: windowController.setWidthPercent
                        )
                        PercentField(
                            label: "Height:",
                            value: windowController.heightPercent,
                            commit: windowController.setHeightPercent
                        )
                        Text("Percent of the screen. Width 30–100%, height 20–100%.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }

                GroupBox("Display") {
                    HStack {
                        Picker("Screen:", selection: Binding(
                            get: { windowController.displayID },
                            set: { windowController.setDisplayID($0) }
                        )) {
                            Text("Auto (follow cursor)").tag(0 as Int)
                            ForEach(NSScreen.screens, id: \.self) { screen in
                                Text(screen.localizedName)
                                    .tag(screenID(for: screen))
                            }
                        }
                        Spacer()
                    }
                    .padding(8)
                }
                if let updater = SparkleUpdater.shared {
                    GroupBox("Updates") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Toggle("Check for updates automatically", isOn: Binding(
                                    get: { updater.automaticallyChecksForUpdates },
                                    set: { updater.automaticallyChecksForUpdates = $0 }
                                ))
                                Spacer()
                            }
                            HStack {
                                Button("Check for Updates…") {
                                    updater.checkForUpdates()
                                }
                                .disabled(!updater.canCheckForUpdates)
                                Spacer()
                            }
                        }
                        .padding(8)
                    }
                }

                Divider()
                    .padding(.top, 8)

                Button(action: {
                    NSApplication.shared.terminate(nil)
                }) {
                    Label("Quit Shade", systemImage: "power")
                }
                .buttonStyle(.plain)
                .foregroundColor(.red)

                Divider()
                    .padding(.top, 8)

                Text("Shade v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (build \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)

                DisclosureGroup("Acknowledgements") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("GhosttyKit")
                            .font(.caption.bold())
                        Text("Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                        Text("MIT License — Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files, to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, subject to the above copyright notice and this permission notice being included in all copies or substantial portions of the Software.")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)

                        Divider()

                        Text("KeyboardShortcuts")
                            .font(.caption.bold())
                        Text("Copyright (c) Sindre Sorhus")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                        Text("MIT License")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                    .padding(8)
                }
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(.dark)
    }

    private func testAndApplyShell() {
        let path = customShellPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { shellTestResult = .notFound; return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) {
            shellTestResult = .notFound
        } else if !fm.isExecutableFile(atPath: path) {
            shellTestResult = .notExecutable
        } else {
            shellTestResult = .ok
            shellPath = path
        }
    }

    private func screenID(for screen: NSScreen) -> Int {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue ?? 0
    }
}

/// A labeled number field for a screen percentage. Commits on Return or when
/// focus leaves; `commit` clamps and returns the value applied, which the field shows.
private struct PercentField: View {
    let label: String
    let value: Int
    let commit: @MainActor (Int) -> Int

    @State private var text: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .frame(width: 56, alignment: .leading)
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 56)
                .focused($focused)
                .onSubmit(apply)
                .onChange(of: focused) {
                    if !focused { apply() }
                }
            Text("%")
                .foregroundColor(.secondary)
        }
        .onAppear { text = String(value) }
        .onChange(of: value) {
            if !focused { text = String(value) }
        }
    }

    private func apply() {
        let digits = text.trimmingCharacters(in: CharacterSet(charactersIn: "%").union(.whitespaces))
        // Show the clamped value, or restore the current one if the input isn't a number.
        text = String(Int(digits).map(commit) ?? value)
    }
}
