import AppKit
import GitLoomUI
import SwiftUI

private let developerCredit = "Developed by Georgios Zacharidis"

struct GitLoomStartupSplash: View {
    var body: some View {
        VStack(spacing: 14) {
            GitLoomBrandIcon(size: 120)
            Text("GitLoom")
                .font(.system(size: 40, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(developerCredit)
                .font(.callout.weight(.medium))
                .foregroundStyle(GitLoomTheme.mutedSage)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RadialGradient(
                colors: [GitLoomTheme.selected, GitLoomTheme.canvas],
                center: .center, startRadius: 8, endRadius: 280
            )
            .ignoresSafeArea()
        }
        .foregroundStyle(GitLoomTheme.primaryInk)
        .accessibilityElement(children: .combine)
    }
}

struct AboutGitLoomView: View {
    private let developerLinks = [
        (title: "Website", url: "https://gzvs.github.io/", symbol: "globe"),
        (title: "GitHub", url: "https://github.com/GZVS", symbol: "chevron.left.forwardslash.chevron.right"),
        (title: "LinkedIn", url: "https://www.linkedin.com/in/zacharidis/", symbol: "person.crop.rectangle")
    ]

    var body: some View {
        VStack(spacing: 14) {
            GitLoomBrandIcon(size: 84)

            VStack(spacing: 5) {
                Text("GitLoom")
                    .font(.system(size: 28, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text("Version \(version)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(GitLoomTheme.mutedSage)
                }
            }

            Text(developerCredit)
                .font(.callout.weight(.medium))

            HStack(spacing: 10) {
                ForEach(developerLinks, id: \.title) { link in
                    if let destination = URL(string: link.url) {
                        Link(destination: destination) {
                            Label(link.title, systemImage: link.symbol)
                                .font(.callout.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(GitLoomTheme.selectedTab, in: RoundedRectangle(cornerRadius: 7))
                        }
                        .foregroundStyle(GitLoomTheme.accent)
                        .help(destination.absoluteString)
                    }
                }
            }
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 24)
        .frame(minWidth: 382)
        .foregroundStyle(GitLoomTheme.primaryInk)
        .background(GitLoomTheme.canvas.ignoresSafeArea())
    }
}

private struct GitLoomBrandIcon: View {
    let size: CGFloat

    private static let packagedImage = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        Group {
            if let image = Self.packagedImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "point.3.filled.connected.trianglepath.dotted")
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(GitLoomTheme.lime)
                    .frame(width: size * 0.9, height: size * 0.9)
                    .background(GitLoomTheme.forest, in: RoundedRectangle(cornerRadius: size * 0.22))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
