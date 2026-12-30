import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// System pickers/share sheet presented the FreeBook way, for LiveContainer.
///
/// SwiftUI `.fileImporter` and `.sheet { UIActivityViewController }` come up
/// as a black screen when the app runs as a LiveContainer guest (share-log
/// black screen, 31/12). FreeBook's fix: no SwiftUI sheet wrapper at all —
/// an invisible anchor view controller in `.background` presents a clear
/// `.overFullScreen` host, the host presents the system controller from
/// `viewDidAppear`, and dismissal chains back before the binding resets.

// MARK: - Document picker

final class DocumentPickerHostViewController: UIViewController, UIDocumentPickerDelegate {
    var allowedContentTypes: [UTType] = []
    var allowsMultipleSelection = false
    var onPick: (([URL]) -> Void)?
    var onCancel: (() -> Void)?
    var onFinished: (() -> Void)?

    private var didPresentPicker = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didPresentPicker else { return }
        didPresentPicker = true
        guard presentedViewController == nil else { return }
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: allowedContentTypes,
            asCopy: true
        )
        picker.delegate = self
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.shouldShowFileExtensions = true
        present(picker, animated: true)
    }

    func documentPicker(
        _ controller: UIDocumentPickerViewController,
        didPickDocumentsAt urls: [URL]
    ) {
        controller.dismiss(animated: true) { [weak self] in
            guard let self else { return }
            self.onPick?(urls)
            self.finishPresentation()
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        controller.dismiss(animated: true) { [weak self] in
            self?.onCancel?()
            self?.finishPresentation()
        }
    }

    private func finishPresentation() {
        let finished = onFinished
        if presentingViewController != nil {
            dismiss(animated: true) {
                DispatchQueue.main.async { finished?() }
            }
        } else {
            DispatchQueue.main.async { finished?() }
        }
    }
}

struct DocumentPickerPresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let allowedContentTypes: [UTType]
    let allowsMultipleSelection: Bool
    let onPick: ([URL]) -> Void
    var onCancel: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let anchor = UIViewController()
        anchor.view.backgroundColor = .clear
        anchor.view.isUserInteractionEnabled = false
        return anchor
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        if isPresented {
            guard context.coordinator.host == nil else { return }
            let host = DocumentPickerHostViewController()
            host.allowedContentTypes = allowedContentTypes
            host.allowsMultipleSelection = allowsMultipleSelection
            host.onPick = onPick
            host.onCancel = onCancel
            host.onFinished = { [weak coordinator = context.coordinator] in
                coordinator?.isPresented.wrappedValue = false
                coordinator?.host = nil
            }
            host.modalPresentationStyle = .overFullScreen
            host.view.backgroundColor = .clear
            context.coordinator.host = host
            uiViewController.present(host, animated: true)
        } else if let host = context.coordinator.host {
            if host.presentingViewController === uiViewController {
                uiViewController.dismiss(animated: true) {
                    context.coordinator.host = nil
                }
            } else {
                context.coordinator.host = nil
            }
        }
    }

    final class Coordinator {
        var isPresented: Binding<Bool>
        var host: DocumentPickerHostViewController?

        init(isPresented: Binding<Bool>) {
            self.isPresented = isPresented
        }
    }
}

// MARK: - Share sheet

final class ShareSheetHostViewController: UIViewController {
    var items: [Any] = []
    var onFinished: (() -> Void)?

    private var didPresentShareSheet = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didPresentShareSheet else { return }
        didPresentShareSheet = true
        guard presentedViewController == nil else { return }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.completionWithItemsHandler = { [weak self] _, _, _, _ in
            self?.finishPresentation()
        }
        present(sheet, animated: true)
    }

    private func finishPresentation() {
        let finished = onFinished
        if presentingViewController != nil {
            dismiss(animated: true) {
                DispatchQueue.main.async { finished?() }
            }
        } else {
            DispatchQueue.main.async { finished?() }
        }
    }
}

struct ShareSheetPresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let items: [Any]

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let anchor = UIViewController()
        anchor.view.backgroundColor = .clear
        anchor.view.isUserInteractionEnabled = false
        return anchor
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        if isPresented {
            guard context.coordinator.host == nil, !items.isEmpty else { return }
            let host = ShareSheetHostViewController()
            host.items = items
            host.onFinished = { [weak coordinator = context.coordinator] in
                coordinator?.isPresented.wrappedValue = false
                coordinator?.host = nil
            }
            host.modalPresentationStyle = .overFullScreen
            host.view.backgroundColor = .clear
            context.coordinator.host = host
            uiViewController.present(host, animated: true)
        } else if let host = context.coordinator.host {
            if host.presentingViewController === uiViewController {
                uiViewController.dismiss(animated: true) {
                    context.coordinator.host = nil
                }
            } else {
                context.coordinator.host = nil
            }
        }
    }

    final class Coordinator {
        var isPresented: Binding<Bool>
        var host: ShareSheetHostViewController?

        init(isPresented: Binding<Bool>) {
            self.isPresented = isPresented
        }
    }
}
