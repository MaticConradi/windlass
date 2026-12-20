//
//  ObjectClipboardButtons.swift
//  Windlass
//

import SwiftUI

/// The "Copy Key" and "Copy S3 URI" buttons for a single object, shared by the object
/// table's context menu and the inspector so the two can't drift apart. Renders as `Label`
/// buttons, which show text in a menu and text-plus-icon in a form.
struct ObjectClipboardButtons: View {
    /// The object whose key and S3 URI the buttons copy.
    let item: S3Item

    var body: some View {
        Button {
            Clipboard.copy(item.key)
        } label: {
            Label("Copy Key", systemImage: "doc.on.doc")
        }
        Button {
            Clipboard.copy(item.s3URI)
        } label: {
            Label("Copy S3 URI", systemImage: "link")
        }
    }
}
