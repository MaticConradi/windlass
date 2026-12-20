//
//  BindingExtensions.swift
//  Windlass
//

import SwiftUI

extension Binding {
    /// A `Bool` binding that reads `true` while an optional holds a value and, when
    /// set to `false`, clears the source back to `nil`. Drives an
    /// `alert`/`confirmationDialog`/`sheet` `isPresented:` from optional state.
    /// - Parameter value: The optional source binding.
    /// - Returns: A `Bool` binding reflecting whether `value` is non-nil.
    static func isPresent<Wrapped>(_ value: Binding<Wrapped?>) -> Binding<Bool> where Value == Bool {
        Binding<Bool>(
            get: { value.wrappedValue != nil },
            set: { if !$0 { value.wrappedValue = nil } }
        )
    }
}

extension Binding where Value == String? {
    /// A non-optional view of an optional string, for text fields: `nil` reads as "", and a
    /// cleared field writes back `nil` rather than persisting an empty string.
    var orEmpty: Binding<String> {
        Binding<String>(
            get: { wrappedValue ?? "" },
            set: { wrappedValue = $0.isEmpty ? nil : $0 }
        )
    }
}
