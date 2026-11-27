import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

extension Color {
    /** The brand blue from the Android theme, used as the app's tint. */
    static let accent: Color = {
        #if os(iOS)
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0x60 / 255, green: 0xCD / 255, blue: 1, alpha: 1) : UIColor(red: 0, green: 0x65 / 255, blue: 0x8F / 255, alpha: 1) })
        #else
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(red: 0x60 / 255, green: 0xCD / 255, blue: 1, alpha: 1) : NSColor(red: 0, green: 0x65 / 255, blue: 0x8F / 255, alpha: 1) })
        #endif
    }()
    /** Apple Music signature red for the Music tab selection tint. */
    static let musicAccent = Color(red: 0.98, green: 0.17, blue: 0.28)
    /** Cards and tiles on the page background. */
    static let card: Color = {
        #if os(iOS)
        Color(uiColor: .secondarySystemBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }()
    /** The plain page background (white or black). */
    static let page: Color = {
        #if os(iOS)
        Color(uiColor: .systemBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }()
    static let placeholder: Color = {
        #if os(iOS)
        Color(uiColor: .tertiarySystemFill)
        #else
        Color(nsColor: .quaternaryLabelColor)
        #endif
    }()
}

struct EmptyState: View {
    let icon: String, title: String, message: String
    var body: some View { ContentUnavailableView(title, systemImage: icon, description: message.isEmpty ? nil : Text(message)) }
}

struct Avatar: View {
    let name: String
    var size: CGFloat = 32
    var body: some View {
        Text(name.prefix(1).uppercased()).font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.white)
            .frame(width: size, height: size).background(Color.accent.gradient, in: .circle)
    }
}

/** The account button every tab shows in its toolbar. */
struct AccountButton: View {
    var body: some View {
        NavigationLink(value: Route.account) { Image(systemName: "person.crop.circle") }.accessibilityLabel("帳號")
    }
}

/**
 * Hand-drawn title rows (where the nav bar is hidden) copy iOS 26's own bar, measured from Photos:
 * 44pt glass buttons 12pt apart, 16pt from the screen edges, right under the status bar.
 */
enum TitleRow {
    static let button: CGFloat = 44, gap: CGFloat = 12, margin: CGFloat = 16
}

extension View {
    /** A bar button in a hand-drawn title row: a 44pt glass circle, as the system bar draws it. */
    func barCircle() -> some View { frame(width: TitleRow.button, height: TitleRow.button).glass(.circle) }

    /** A hand-drawn title row's margins, matching the system bar. */
    func titleRowPadding() -> some View { padding(.horizontal, TitleRow.margin).padding(.bottom, 12) }

    /** Liquid Glass behind a floating control, or a material before iOS 26 and macOS 26. */
    @ViewBuilder func glass<S: Shape>(_ shape: S) -> some View {
        if #available(iOS 26, macOS 26, *) {
            glassEffect(.regular.interactive(), in: shape).contentShape(shape)
        } else {
            background(.ultraThinMaterial, in: shape).contentShape(shape)
        }
    }
}

/** Shows an error from any page as a short message at the bottom. */
@Observable final class Toast {
    static let shared = Toast()
    var message: String?
    private var task: Task<Void, Never>?
    func show(_ m: String) {
        message = m
        task?.cancel()
        task = Task { try? await Task.sleep(for: .seconds(3)); if !Task.isCancelled { message = nil } }
    }
}

/** Runs [body], showing its error as a toast. */
func attempt(_ body: () async throws -> Void) async {
    do { try await body() } catch is CancellationError {} catch { Toast.shared.show(error.localizedDescription) }
}
