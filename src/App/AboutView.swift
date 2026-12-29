// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import AppKit
import SwiftUI

enum AppInfo {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    static func document(_ name: String, _ type: String) -> String? {
        Bundle.main.url(forResource: name, withExtension: type).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
}

struct AboutView: View {
    private enum Page: Hashable { case privacy, licenses }
    @State private var page = Page.privacy

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 76, height: 76).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Keel").font(.system(size: 18, weight: .semibold))
                    Text(tr("about.version", AppInfo.version)).foregroundStyle(Theme.secondary)
                    Text(tr("about.author"))
                    Text(tr("about.rights")).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            Divider().overlay(Theme.line)
            HStack {
                ChoiceRow(options: [(.privacy, tr("about.privacy")), (.licenses, tr("about.licenses"))], selection: $page)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            ScrollView {
                DocumentText(source: page == .privacy ? privacy : licenses)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
            }
        }
        .frame(width: 520, height: 500)
        .background(Theme.panel)
        .foregroundStyle(Theme.text)
        .font(.system(size: 13))
    }

    /// Angielski tekst to plik z repozytorium, pozostałe języki mają tłumaczenie w swoich zasobach.
    private var privacy: String {
        Localizer.shared.table["privacy.text"] ?? AppInfo.document("PRIVACY_POLICY", "md") ?? ""
    }

    private var licenses: String {
        (AppInfo.document("THIRD_PARTY_NOTICES", "txt") ?? tr("about.noLibraries")) + "\n\n" + tr("about.independent")
    }
}

/// Nagłówki, punkty i akapity z prostego Markdownu.
private struct DocumentText: View {
    let source: String

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(source.split(separator: "\n").enumerated()), id: \.offset) { _, line in
                if line.hasPrefix("#") {
                    Text(line.drop { $0 == "#" || $0 == " " }).font(.system(size: 13, weight: .semibold)).padding(.top, 6)
                } else if line.hasPrefix("- ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) { Text("•"); paragraph(line.dropFirst(2)) }
                } else {
                    paragraph(line)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func paragraph(_ line: Substring) -> Text {
        Text((try? AttributedString(markdown: String(line))) ?? AttributedString(String(line)))
    }
}
