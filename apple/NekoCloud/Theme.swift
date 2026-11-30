import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

extension Color {
    /** The app's tint: the system accent for now. */
    static let accent: Color = .accentColor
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
        #if os(macOS)
        // The Mac keeps the account in its own window (⌘,).
        SettingsLink { Image(systemName: "person.crop.circle") }.accessibilityLabel("帳號")
        #else
        NavigationLink(value: Route.account) { Image(systemName: "person.crop.circle") }.accessibilityLabel("帳號")
        #endif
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

    /** Pull to refresh; the Mac has no pull, so there it also adds a 重新整理 toolbar button (⌘R). */
    @ViewBuilder func reloadable(_ action: @escaping @MainActor @Sendable () async -> Void) -> some View {
        #if os(macOS)
        refreshable(action: action).toolbar {
            ToolbarItem {
                Button("重新整理", systemImage: "arrow.clockwise") { Task { await action() } }.keyboardShortcut("r")
            }
        }
        #else
        refreshable(action: action)
        #endif
    }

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
