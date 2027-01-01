import MijiaCore
import SwiftUI

/// The entry on upstream's settings page.
struct ExtensionSettingsEntry: View {
    let open: () -> Void

    var body: some View {
        ExtensionSection(L10n.tr("扩展", "Extensions")) {
            SettingsGroup {
                Button(action: open) {
                    HStack(spacing: 10) {
                        Image(systemName: "puzzlepiece.extension").font(.system(size: 18)).frame(width: 24).accessibilityHidden(true)
                        Text(L10n.tr("Matter 桥接", "Matter Bridge")).font(.system(size: 13))
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 11)
                    .frame(maxWidth: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct ExtensionSettingsPage: View {
    let host: ExtensionHost

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(host.extensions, id: \.id) { $0.settings() }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }
}

struct ExtensionSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).padding(.leading, 3)
            content
        }
    }
}

struct ExtensionToggleRow: View {
    let title: String
    let symbol: String
    @Binding var isOn: Bool
    var subtitle: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 18)).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13))
                if let subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
    }
}
