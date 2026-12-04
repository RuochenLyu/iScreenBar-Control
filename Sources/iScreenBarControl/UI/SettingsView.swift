import SwiftUI

/// Single-page settings window content: a grouped `Form`, the same idiom as System Settings.
/// Every change applies immediately; there is no OK / Cancel.
struct SettingsView: View {
    static let width: CGFloat = 460

    @Bindable var store: LightStore
    let loginItem: LoginItemController

    var body: some View {
        Form {
            presenceSection
            automationSection
            loginSection
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { loginItem.refresh() }
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in
            loginItem.refresh()
        }
    }

    // MARK: - Presence

    private var presenceSection: some View {
        Section {
            Toggle(
                L10n.string("mode.presence"),
                isOn: Binding(
                    get: { store.isPresenceEnabled },
                    set: { store.setPresenceEnabled($0) }
                )
            )
            .disabled(!store.isConnected)

            Group {
                Picker(L10n.string("settings.presence.away_timeout"), selection: $store.presenceAwayTimeout) {
                    ForEach(PresenceAwayTimeout.allCases) { timeout in
                        Text(L10n.minutes(timeout.minutes)).tag(timeout)
                    }
                }

                Picker(L10n.string("settings.presence.sensitivity"), selection: $store.presenceSensitivity) {
                    ForEach(PresenceSensitivity.allCases) { sensitivity in
                        Text(L10n.string(sensitivity.localizationKey)).tag(sensitivity)
                    }
                }
            }
            .pickerStyle(.menu)
            .disabled(!store.isConnected || !store.isPresenceEnabled)
        } footer: {
            footer(
                store.isConnected
                    ? L10n.string("settings.presence.footer")
                    : L10n.string("settings.presence.disconnected_footer")
            )
        }
    }

    // MARK: - Automation

    private var automationSection: some View {
        Section {
            Toggle(L10n.string("settings.sleep_sync"), isOn: $store.sleepSyncEnabled)
            Toggle(L10n.string("settings.camera_sync"), isOn: $store.cameraSyncEnabled)
        }
    }

    // MARK: - Open at Login

    @ViewBuilder
    private var loginSection: some View {
        Section {
            if loginItem.state == .requiresApproval {
                LabeledContent(L10n.string("settings.open_at_login")) {
                    Button(L10n.string("settings.login_needs_approval")) {
                        loginItem.openSystemSettings()
                    }
                }
            } else {
                Toggle(
                    L10n.string("settings.open_at_login"),
                    isOn: Binding(
                        get: { loginItem.state == .enabled },
                        set: { loginItem.setEnabled($0) }
                    )
                )
                .disabled(loginItem.state == .unavailable)
            }
        } footer: {
            if loginItem.state == .unavailable {
                footer(L10n.string("settings.login_requires_applications_tip"))
            }
        }
    }

    private func footer(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension PresenceSensitivity {
    var localizationKey: String {
        switch self {
        case .low: return "settings.sensitivity.low"
        case .medium: return "settings.sensitivity.medium"
        case .high: return "settings.sensitivity.high"
        }
    }
}

extension L10n {
    static func minutes(_ count: Int) -> String {
        String(format: string("settings.presence.minutes_fmt"), locale: .current, count)
    }
}
