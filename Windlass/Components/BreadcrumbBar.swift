//
//  BreadcrumbBar.swift
//  Windlass
//

import SwiftUI

/// One segment of a `BreadcrumbBar`: a labeled, tappable location in a path.
struct Crumb {
    let title: String
    let systemImage: String?
    /// Whether this crumb is the current location; rendered emphasized and disabled.
    let isCurrent: Bool
    let action: () -> Void
    /// The location this crumb stands for, when it should also accept dropped items. Left
    /// nil by the picker sheets, which navigate but have nothing to drop onto.
    let dropDestination: S3Location?

    /// Creates a breadcrumb segment.
    /// - Parameters:
    ///   - title: The text shown for the segment.
    ///   - systemImage: An optional SF Symbol shown before the title.
    ///   - isCurrent: Whether the segment is the current location.
    ///   - dropDestination: The location items dropped on this crumb should move to.
    ///   - action: Invoked when the segment is tapped (ignored while current).
    init(_ title: String, systemImage: String? = nil, isCurrent: Bool,
         dropDestination: S3Location? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isCurrent = isCurrent
        self.dropDestination = dropDestination
        self.action = action
    }

    /// The crumbs for the folder segments of `prefix`, in order, with the last marked
    /// current. Folder segments carry no icon, so they read as plain path text after the
    /// leading connection and bucket crumbs.
    /// - Parameters:
    ///   - prefix: The folder prefix; "" yields no crumbs.
    ///   - dropDestination: Supplies the location items dropped on a segment move to,
    ///     given that segment's cumulative prefix. Omitted by sheets, which navigate
    ///     but accept no drops.
    ///   - onSelect: Invoked with the cumulative prefix of the tapped segment.
    /// - Returns: One crumb per segment of `prefix`.
    static func folderCrumbs(
        forPrefix prefix: String,
        dropDestination: ((String) -> S3Location)? = nil,
        onSelect: @escaping (String) -> Void
    ) -> [Crumb] {
        let segments = S3Path.breadcrumbs(forPrefix: prefix)
        return segments.enumerated().map { index, segment in
            Crumb(segment.name,
                  isCurrent: index == segments.count - 1,
                  dropDestination: dropDestination?(segment.prefix)) {
                onSelect(segment.prefix)
            }
        }
    }
}

/// A Finder-like horizontal breadcrumb: tappable crumbs separated by chevrons that
/// scrolls when the path is long. The current crumb is emphasized and non-interactive.
struct BreadcrumbBar: View {
    let crumbs: [Crumb]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    CrumbButton(crumb: crumb)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }
}

/// One crumb. Also a drop target when the crumb names a real location, so items can be moved
/// to any ancestor — the usual way to move something "back up" a level.
private struct CrumbButton: View {
    let crumb: Crumb

    @Environment(AppEnvironment.self) private var environment
    @Environment(BrowserWindow.self) private var window

    var body: some View {
        // A negative inset lets the highlight bleed past the button to cancel the parent
        // HStack's spacing, so adjacent crumbs' highlights don't leave a gap.
        button.springLoadedDropTarget(cornerRadius: 4, horizontalInset: -4) { isTargeted, springLoader in
            guard let destination = crumb.dropDestination else { return nil }
            return SpringLoadedDropDelegate(
                destination: destination,
                transfers: environment.transfers,
                dragContext: environment.dragContext,
                windowID: window.id,
                springLoader: springLoader,
                isTargeted: isTargeted,
                // Navigating to the crumb mid-drag lets the drag continue into a folder
                // there, the same as spring-loading a folder row.
                springLoad: crumb.isCurrent ? nil : crumb.action
            )
        }
    }

    private var button: some View {
        Button(action: crumb.action) {
            HStack(spacing: 4) {
                if let systemImage = crumb.systemImage { Image(systemName: systemImage) }
                Text(crumb.title)
            }
            .font(.callout)
            .fontWeight(crumb.isCurrent ? .semibold : .regular)
            .foregroundStyle(crumb.isCurrent ? .primary : .secondary)
        }
        .buttonStyle(.plain)
        .disabled(crumb.isCurrent)
    }
}
