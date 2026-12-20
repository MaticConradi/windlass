//
//  DropTargetModifiers.swift
//  Windlass
//

import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// Draws the standard accent-colored drop highlight behind the view while `isTargeted`.
    /// - Parameters:
    ///   - isTargeted: Whether a drag is currently over the target.
    ///   - cornerRadius: The highlight's corner radius.
    ///   - horizontalInset: Horizontal padding applied to the highlight; a negative value
    ///     lets it bleed past the view's bounds (used to cancel a parent stack's spacing).
    /// - Returns: The view with the highlight drawn behind it while targeted.
    func dropHighlight(isTargeted: Bool, cornerRadius: CGFloat, horizontalInset: CGFloat = 0) -> some View {
        background(DropHighlight(isTargeted: isTargeted, cornerRadius: cornerRadius, horizontalInset: horizontalInset))
    }

    /// Makes the view a spring-loaded drop target: it owns the per-target "is the drag over
    /// me" flag and dwell timer, draws the drop highlight while targeted, and installs the
    /// drop delegate. When `delegate` returns `nil` the view is left as a plain, non-droppable
    /// view.
    /// - Parameters:
    ///   - cornerRadius: The drop highlight's corner radius.
    ///   - horizontalInset: Horizontal bleed for the highlight (default none).
    ///   - types: The drag content types the target accepts; defaults to in-app items plus
    ///     Finder files.
    ///   - delegate: Builds the drop delegate from the owned `isTargeted` binding and spring
    ///     loader, or returns `nil` for a view that shouldn't accept drops.
    /// - Returns: The view wired as a spring-loaded drop target.
    func springLoadedDropTarget(
        cornerRadius: CGFloat,
        horizontalInset: CGFloat = 0,
        types: [UTType] = FileDropSupport.acceptedTypes,
        delegate: @escaping (Binding<Bool>, SpringLoader) -> SpringLoadedDropDelegate?
    ) -> some View {
        modifier(SpringLoadedDropTarget(cornerRadius: cornerRadius, horizontalInset: horizontalInset,
                                        types: types, makeDelegate: delegate))
    }
}

/// The accent highlight drawn behind a drop target while a drag hovers over it.
private struct DropHighlight: View {
    let isTargeted: Bool
    let cornerRadius: CGFloat
    let horizontalInset: CGFloat

    var body: some View {
        if isTargeted {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(Color.accentColor.opacity(0.22))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .strokeBorder(Color.accentColor, lineWidth: 1)
                }
                .padding(.horizontal, horizontalInset)
        }
    }
}

/// Owns the two pieces of per-target state a `DropDelegate` (a value rebuilt each render)
/// can't hold itself — whether a drag is currently over the target, and the dwell timer that
/// spring-loads it — and wires the highlight and drop delegate around a view.
private struct SpringLoadedDropTarget: ViewModifier {
    let cornerRadius: CGFloat
    let horizontalInset: CGFloat
    let types: [UTType]
    let makeDelegate: (Binding<Bool>, SpringLoader) -> SpringLoadedDropDelegate?

    @State private var isTargeted = false
    @State private var springLoader = SpringLoader()

    func body(content: Content) -> some View {
        if let delegate = makeDelegate($isTargeted, springLoader) {
            content
                .dropHighlight(isTargeted: isTargeted, cornerRadius: cornerRadius, horizontalInset: horizontalInset)
                .onDrop(of: types, delegate: delegate)
        } else {
            content
        }
    }
}
