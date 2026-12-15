//
//  PreferencesView.swift
//  Bluesnooze
//
//  Created on 2026-10-20.
//

import SwiftUI

struct PreferencesView: View {
    @Bindable var preferences: Preferences = .shared
    @Bindable var appState: AppState = .shared

    var body: some View {
        VStack(spacing: 0) {
            // Header Tabs
            HStack(spacing: 6) {
                ForEach(SettingsTab.allCases) { tab in
                    tabButton(for: tab)
                }
                Spacer()

                // Live status capsule
                HStack(spacing: 6) {
                    Circle()
                        .fill(appState.status == .active ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(appState.status.displayText)
                        .font(.caption)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
                .fixedSize(horizontal: true, vertical: false)

                // Exit to Background button
                Button {
                    AppDelegate.shared?.enterBackgroundMode()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 10, weight: .bold))
                        Text(NSLocalizedString("Exit to Background", comment: ""))
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.blue.opacity(0.12), in: Capsule())
                    .foregroundStyle(.blue)
                }
                .buttonStyle(.plain)
                .help(NSLocalizedString("Exit to Background Description", comment: ""))

                // Quick Quit button
                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.red)
                        .padding(6)
                        .background(Color.red.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .help(NSLocalizedString("Quit Application", comment: ""))
            }
            .padding(16)
            .background(.thinMaterial)

            Divider()

            // Content Area
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 20) {
                    switch appState.selectedTab {
                    case .bluetooth:
                        BluetoothPreferencesTab(preferences: preferences, appState: appState)
                    case .wifi:
                        WiFiPreferencesTab(preferences: preferences, appState: appState)
                    case .schedule:
                        SchedulePreferencesTab()
                    case .startup:
                        StartupPreferencesTab()
                    case .general:
                        GeneralPreferencesTab(preferences: preferences)
                    case .about:
                        AboutPreferencesTab()
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 780, height: 580)
        .background(.regularMaterial)
        .id(preferences.appLanguage.rawValue)
        .environment(\.locale, preferences.appLanguage.locale ?? Locale.autoupdatingCurrent)
        .onAppear {
            appState.refreshHardwareStates()
        }
    }

    private func tabButton(for tab: SettingsTab) -> some View {
        Button {
            withAnimation(.spring(duration: 0.35, bounce: 0.2)) {
                appState.selectedTab = tab
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tab.iconName)
                    .font(.system(size: 12, weight: .medium))
                Text(tab.localizedTitle)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                appState.selectedTab == tab
                    ? AnyShapeStyle(.tint.opacity(0.18))
                    : AnyShapeStyle(.clear),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(appState.selectedTab == tab ? Color.accentColor.opacity(0.3) : .clear, lineWidth: 1)
            )
            .foregroundStyle(appState.selectedTab == tab ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    PreferencesView()
}
