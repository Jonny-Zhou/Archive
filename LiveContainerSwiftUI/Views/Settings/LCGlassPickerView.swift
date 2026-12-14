//
//  LCGlassPickerView.swift
//  LiveContainerSwiftUI
//
//  A pushed choice page in the glass style of the pages around it: the
//  choices as glass rows over the wallpaper, a check on the one chosen,
//  and a tap that chooses and goes back, as the Settings app's own
//  choice pages behave. It stands in for the system Picker's pushed
//  page, which paints its own opaque background and rows and so sits
//  black over the wallpaper instead of on it (ZC 2.0.0.42).
//

import SwiftUI

/// One choice page: `title` over the list, the chosen option checked.
/// Choosing writes `selection` and pops back to the page that pushed
/// it, which shows the new value in its row.
struct LCGlassPickerView<Value: Hashable>: View {
    /// One choice: the value it writes and how it reads. `subtitle`
    /// rides under the title in smaller gray type, for choices whose
    /// name alone doesn't say which is which.
    struct Option {
        let value: Value
        let title: String
        var subtitle: String? = nil
    }

    /// The page's title, and the row's name on the page that pushed it.
    let title: String
    /// The value chosen, written as soon as a row is tapped.
    @Binding var selection: Value
    /// The choices, in the order they show.
    let options: [Option]
    /// A note under the choices, when the setting needs one.
    var footer: String? = nil

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                // By position, not by value: two choices can carry
                // the same value (an emulator with no path of its
                // own reads as "" beside the "" of None), and the
                // list still owes each its own row.
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    Button {
                        selection = option.value
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.title)
                                    .foregroundStyle(.primary)
                                if let subtitle = option.subtitle {
                                    Text(subtitle)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if option.value == selection {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(option.value == selection ? .isSelected : [])
                }
            } footer: {
                if let footer {
                    Text(footer)
                }
            }
            .listRowBackground(LCGlassRowBackground())
        }
        .lcGlassForm()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The row that opens a choice page: the setting's name and, beside
/// it, the choice in force, as a system Picker's row shows them.
/// `valueTitle` overrides that reading where the value in force
/// isn't among the choices — a tweak folder since deleted still
/// reads as its name, as the menu it replaces read it.
struct LCGlassPickerLink<Value: Hashable>: View {
    /// The setting's name, and the choice page's title.
    let title: String
    /// The value chosen, written by the choice page.
    @Binding var selection: Value
    /// The choices the page offers, in order.
    let options: [LCGlassPickerView<Value>.Option]
    /// A note under the choices on the page, when the setting needs one.
    var footer: String? = nil
    /// How the value in force reads in the row, when it isn't simply
    /// the chosen option's title.
    var valueTitle: String? = nil

    var body: some View {
        NavigationLink {
            LCGlassPickerView(title: title, selection: $selection, options: options, footer: footer)
                .settingsPageMargins()
                .presentedPageBacking()
        } label: {
            LabeledContent(title, value: valueTitle ?? selectedTitle)
        }
    }

    /// The chosen option's title, or nothing when the value in force
    /// is none of them, as a system Picker's row reads then.
    private var selectedTitle: String {
        options.first { $0.value == selection }?.title ?? ""
    }
}
