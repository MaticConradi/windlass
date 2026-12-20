//
//  PreviewLoadingOverlay.swift
//  Windlass
//

import SwiftUI

/// Shown over the browser while an object downloads for Quick Look: which file, how far along,
/// and a way to stop — a large object can otherwise take minutes to appear.
struct PreviewLoadingOverlay: View {
    let loading: PreviewController.Loading
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("Preparing “\(loading.fileName)” for Quick Look…")
                .lineLimit(1)
                .truncationMode(.middle)
            ProgressView(loading.progress)
                .frame(width: 260)
            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
        }
        .padding(20)
        .frame(maxWidth: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}
