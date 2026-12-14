//
//  AppearanceSettingsView.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// Settings > Appearance: zContainer's app theme, Light, Dark or Automatic as
/// iOS is, which apps' icons follow too; whether the Home button floats over
/// the apps you open, which it doesn't until it's turned on here, while
/// zContainer's own screens always show it; on iPad, whether the dock shows
/// the apps opened most recently after its icons, as iPadOS's Show Suggested
/// and Recent Apps in Dock does, on until it's turned off; and zContainer's
/// own icon on the iPhone's Home Screen, which a second zContainer doesn't
/// offer, so it keeps the icon that tells it apart.
struct AppearanceSettingsView: View {
    @AppStorage(AppAppearance.storageKey, store: LCUtils.appGroupUserDefault) private var appearance = AppAppearance.automatic

    /// Whether apps show the Home button, which TweakLoader reads as
    /// "LCShowHomeButtonInApps" before it draws the button over an app. Off
    /// until it's turned on.
    @AppStorage("LCShowHomeButtonInApps") private var showsHomeButtonInApps = false

    /// How solid the floating Home button is over multitask
    /// apps, as the quick bar's opacity sets the bar's.
    @AppStorage("ZCHomeButtonOpacity", store: LCUtils.appGroupUserDefault) private var homeButtonOpacity: Double = 1.0

    /// Whether the iPad's dock shows recent apps, which the Home Screen
    /// follows.
    @AppStorage(HomeDockRecents.settingKey) private var showsDockRecents = true

    var body: some View {
        List {
            Section {
                AppThemePicker(appearance: $appearance)
            } header: {
                Text("zc.settings.appearance.theme".loc)
                    .settingsSectionHeader()
            }
            .listRowBackground(LCGlassRowBackground())

            Section {
                Toggle("zc.settings.appearance.homeButtonInApps".loc, isOn: $showsHomeButtonInApps)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("zc.settings.appearance.homeButtonOpacity".loc)
                            .foregroundColor(.primary)
                        Spacer()
                        Text("\(Int(homeButtonOpacity * 100))%")
                            .foregroundColor(.secondary)
                            .font(.caption)
                    }
                    Slider(value: $homeButtonOpacity, in: 0...1) {
                        Text("zc.settings.appearance.homeButtonOpacity".loc)
                    }
                    .tint(.accentColor)
                }
                .padding(.vertical, 4)
            } footer: {
                Text("zc.settings.appearance.homeButtonInAppsFooter".loc)
            }
            .listRowBackground(LCGlassRowBackground())

            if !SharedModel.isPhone {
                Section {
                    Toggle("zc.settings.appearance.dockRecents".loc, isOn: $showsDockRecents)
                } footer: {
                    Text("zc.settings.appearance.dockRecentsFooter".loc)
                }
                .listRowBackground(LCGlassRowBackground())
            }

            if UIApplication.shared.supportsAlternateIcons && DataManager.shared.model.multiLCStatus != 2 {
                Section {
                    AppIconPicker()
                } header: {
                    Text("zc.settings.appIcon".loc)
                        .settingsSectionHeader()
                }
                .listRowBackground(LCGlassRowBackground())
            }
        }
        .lcGlassForm()
        .navigationTitle("zc.settings.appearance".loc)
        .navigationBarTitleDisplayMode(.inline)
    }
}
