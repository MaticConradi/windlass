//
//  TransfersButton.swift
//  Windlass
//

import SwiftUI

/// Toolbar button showing operation activity, opening a popover with the list.
struct TransfersButton: View {
    let coordinator: TransferCoordinator
    @State private var showPopover = false

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            Label("Operations", systemImage: "arrow.up.arrow.down")
        }
        .badge(coordinator.activeCount)
        .help("Operations")
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            TransfersPopover(coordinator: coordinator)
        }
    }
}

/// The popover contents: a header with a "Clear" action over the scrolling list of transfer
/// rows, or an empty state when there are none.
private struct TransfersPopover: View {
    let coordinator: TransferCoordinator

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Operations").font(.headline)
                Spacer()
                Button("Clear") { coordinator.clearFinished() }
                    .disabled(!coordinator.transfers.contains(where: \.isFinished))
            }
            .padding(12)
            Divider()

            if coordinator.transfers.isEmpty {
                ContentUnavailableView("No Operations", systemImage: "arrow.down.circle")
                    .frame(height: 200)
            } else {
                ScrollView {
                    // Lazy: a drop of many files is a row each, and every progress update would
                    // otherwise rebuild all of them.
                    LazyVStack(spacing: 10) {
                        ForEach(coordinator.transfers) { item in
                            TransferRow(item: item, coordinator: coordinator)
                        }
                    }
                    .padding(12)
                }
            }
        }
        .frame(width: 360, height: 300)
    }
}

/// One transfer's row: a direction icon, its file name and status line, and a trailing
/// cancel / reveal / retry control chosen by its state.
private struct TransferRow: View {
    let item: TransferItem
    let coordinator: TransferCoordinator
    @Environment(BrowserWindow.self) private var window

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: iconName)
                .foregroundStyle(.secondary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.fileName).lineLimit(1)
                statusLine
                if case .running = item.state, let detail = item.detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer()
            trailing
        }
    }

    /// The SF Symbol representing the transfer's direction.
    private var iconName: String {
        switch item.direction {
        case .download: "arrow.down"
        case .upload: "arrow.up"
        case .delete: "trash"
        case .copy: "arrow.left.arrow.right"
        case .move: "arrow.right"
        case .rename: "pencil"
        }
    }

    /// The status text or progress bar for the transfer's current state.
    @ViewBuilder
    private var statusLine: some View {
        switch item.state {
        case .queued:
            Text("Queued").font(.caption).foregroundStyle(.secondary)
        case .checking:
            ProgressView()
                .progressViewStyle(.linear)
                .controlSize(.small)
        case .running(let fraction):
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .controlSize(.small)
        case .completed:
            Text("Completed").font(.caption).foregroundStyle(.green)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
        case .cancelled:
            Text("Cancelled").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The trailing control for the transfer's state: cancel while active, reveal the local file
    /// of a finished download/upload, retry a retryable failure, or nothing.
    @ViewBuilder
    private var trailing: some View {
        switch item.state {
        case .queued, .running:
            Button {
                coordinator.cancel(item.id)
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Cancel")
        case .completed where item.localURL != nil:
            Button {
                coordinator.reveal(item)
            } label: {
                Image(systemName: "magnifyingglass.circle")
            }
            .buttonStyle(.plain)
            .help("Reveal in Finder")
        case .failed where coordinator.canRetry(item):
            Button {
                coordinator.retry(item.id, window: window.id)
            } label: {
                Image(systemName: "arrow.clockwise.circle")
            }
            .buttonStyle(.plain)
            .help("Retry")
        case .completed, .checking, .failed, .cancelled:
            EmptyView()
        }
    }
}
