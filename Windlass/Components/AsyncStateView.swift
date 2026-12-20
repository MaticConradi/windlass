//
//  AsyncStateView.swift
//  Windlass
//

import SwiftUI

/// Wraps content with consistent loading and error presentation.
/// Empty state is left to the content (e.g. a table's own overlay).
struct AsyncStateView<Content: View>: View {
    var isLoading: Bool
    var errorMessage: String?
    var retry: (() -> Void)? = nil
    @ViewBuilder var content: Content

    var body: some View {
        if isLoading {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            ContentUnavailableView {
                Label("Something Went Wrong", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                if let retry {
                    Button("Retry", action: retry)
                }
            }
        } else {
            content
        }
    }
}
