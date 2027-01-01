#if os(iOS)
import SwiftUI
import UIKit

///
struct PodcastsView: View {
    @State private var route: Int?

    var body: some View {
        PodcastPagesRepresentable { route = $0 }
            .ignoresSafeArea()
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("播客")
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationDestination(item: $route) { id in
                PodcastRadioScreen(radioID: id)
            }
    }
}

struct PodcastRadioScreen: View {
    let radioID: Int

    var body: some View {
        PodcastRadioPageRepresentable(radioID: radioID)
            .ignoresSafeArea()
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
    }
}

struct PodcastDetailView: View {
    let radio: PodcastRadio

    var body: some View {
        PodcastRadioPageRepresentable(radioID: radio.id, seed: radio)
            .ignoresSafeArea()
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
    }
}

struct PodcastCard: View {
    let radio: PodcastRadio

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CachedAsyncImage(url: radio.picUrl?.resizedImageURL(384))
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            Text(radio.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var subtitle: String {
        if let text = radio.recommendText, !text.isEmpty { return text }
        if let host = radio.dj?.nickname, !host.isEmpty { return host }
        return String(localized: "\(radio.programCount) 期")
    }
}

// MARK: - UIKit hosting

private struct PodcastPagesRepresentable: UIViewControllerRepresentable {
    let onOpenRadio: (Int) -> Void

    func makeUIViewController(context: Context) -> PodcastsViewController {
        let controller = PodcastsViewController()
        controller.onLoginRequired = { [weak controller] in
            controller?.presentLoginSheet()
        }
        controller.onOpenRadio = { onOpenRadio($0) }
        controller.view.backgroundColor = .systemGroupedBackground
        controller.loadViewIfNeeded()
        return controller
    }

    func updateUIViewController(_ controller: PodcastsViewController, context: Context) {
        controller.onOpenRadio = { onOpenRadio($0) }
    }
}

private struct PodcastRadioPageRepresentable: UIViewControllerRepresentable {
    let radioID: Int
    var seed: PodcastRadio?
    var onTitleChange: ((String) -> Void)?

    final class Coordinator {
        var onTitleChange: ((String) -> Void)?

        init(onTitleChange: ((String) -> Void)?) {
            self.onTitleChange = onTitleChange
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTitleChange: onTitleChange) }

    func makeUIViewController(context: Context) -> PodcastRadioViewController {
        let controller = PodcastRadioViewController(radioID: radioID, seed: seed)
        controller.onTitleChange = { [weak coordinator = context.coordinator] in
            coordinator?.onTitleChange?($0)
        }
        controller.loadViewIfNeeded()
        controller.view.backgroundColor = .systemBackground
        return controller
    }

    func updateUIViewController(_ controller: PodcastRadioViewController, context: Context) {
        context.coordinator.onTitleChange = onTitleChange
    }
}
#endif
