// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import SwiftUI

/// The notices and licenses of what the app ships, as its bundle holds them (Acknowledgements.txt,
/// which packaging writes).
struct AcknowledgementsView: View {
    private let text: String = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        ?? "\(Brand.name) is a fork of Splash by Inco AI, under the Apache License 2.0. This build has no acknowledgements file; a packaged one does."

    var body: some View {
        ScrollView {
            Text(text)
                .font(.system(size: Zoom.scaled(11), design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
        }
        .frame(minWidth: 560, minHeight: 480)
    }
}
