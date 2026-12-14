//
//  LCLicenseView.swift
//  LiveContainerSwiftUI
//
//  One license's full text, which can be copied, or a link to it online when
//  its file couldn't be read.
//

import SwiftUI

struct LCLicenseView: View {
    let license: LCLicense

    @Environment(\.colorScheme) private var colorScheme

    /// The license's text, once it's read from its file.
    @State private var text: String?

    /// Whether reading the file has finished, so the link shows only once it's
    /// known the text isn't there, not while it's read.
    @State private var hasLoaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading) {
                if let text {
                    Text(verbatim: text)
                        .font(.footnote)
                        .textSelection(.enabled)
                } else if hasLoaded {
                    Link(destination: license.url) {
                        Text("lc.about.licenseMissing".loc)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The text on a glass card over the wallpaper, as the
            // rows of the pages around it sit on glass: straight on
            // the picture, small type loses its contrast wherever
            // the picture runs bright (ZC 2.0.0.42). No card while
            // the text is still being read, so an empty one never
            // flashes in its place.
            .padding(16)
            .background {
                if text != nil || hasLoaded {
                    lcGlassRoundedBackground(cornerRadius: 16)
                }
            }
            .padding()
        }
        // The glass forms' scrim behind the whole page, so the
        // wallpaper around the card keeps the same contrast floor
        // the form pages have.
        .background(colorScheme == .dark
            ? Color.black.opacity(0.10)
            : Color.white.opacity(0.16))
        .navigationTitle(license.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(load)
    }

    private func load() async {
        text = await license.text()
        hasLoaded = true
    }
}
