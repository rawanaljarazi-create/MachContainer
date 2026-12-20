import SwiftUI
#if canImport(UIKit)
import UIKit
import QuartzCore

/// Manages native in-process UIKit / CAMetalLayer surface handoff for loaded guest `.app` bundles
/// (such as real upstream Sileo, Zebra, or Irisin) within the host app's `UIWindowScene`.
@MainActor
@Observable
public final class GuestDisplaySurfaceHost: GuestDisplayBridge {
    public private(set) var activeGuestTitle: String?
    public private(set) var activeGuestController: UIViewController?
    public var isPresentingGuest: Bool { activeGuestController != nil }

    public init() {}

    public func attachGuestRootViewController(_ controller: UIViewController, title: String) {
        detachGuestSurface()
        activeGuestTitle = title
        activeGuestController = controller
    }

    public func detachGuestSurface() {
        if let existing = activeGuestController {
            existing.willMove(toParent: nil)
            existing.view.removeFromSuperview()
            existing.removeFromParent()
        }
        activeGuestController = nil
        activeGuestTitle = nil
    }
}

/// Embeds an attached guest `UIViewController` cleanly inside SwiftUI with safe-area isolation
/// and deterministic teardown when dismissed.
public struct GuestSurfaceContainerView: UIViewControllerRepresentable {
    public let guestController: UIViewController

    public init(guestController: UIViewController) {
        self.guestController = guestController
    }

    public func makeUIViewController(context: Context) -> UIViewController {
        let host = UIViewController()
        host.view.backgroundColor = .systemBackground
        embed(guestController, inside: host)
        return host
    }

    public func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        if uiViewController.children.first !== guestController {
            for child in uiViewController.children {
                child.willMove(toParent: nil)
                child.view.removeFromSuperview()
                child.removeFromParent()
            }
            embed(guestController, inside: uiViewController)
        }
    }

    public static func dismantleUIViewController(_ uiViewController: UIViewController, coordinator: ()) {
        for child in uiViewController.children {
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
    }

    private func embed(_ child: UIViewController, inside parent: UIViewController) {
        parent.addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        parent.view.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.topAnchor.constraint(equalTo: parent.view.topAnchor),
            child.view.bottomAnchor.constraint(equalTo: parent.view.bottomAnchor),
            child.view.leadingAnchor.constraint(equalTo: parent.view.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: parent.view.trailingAnchor)
        ])
        child.didMove(toParent: parent)
    }
}
#endif
