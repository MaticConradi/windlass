//
//  FailableDecodable.swift
//  Windlass
//

import Foundation

/// Wraps a `Decodable` element so a decoding failure yields `nil` instead of
/// aborting the whole container. Decoding `[FailableDecodable<T>]` therefore keeps
/// every element that decodes cleanly and drops only the bad ones — used to make
/// `connections.json` resilient to a single corrupt/old record.
nonisolated struct FailableDecodable<Wrapped: Decodable>: Decodable {
    let value: Wrapped?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        value = try? container.decode(Wrapped.self)
    }
}
