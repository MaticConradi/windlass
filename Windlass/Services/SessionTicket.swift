//
//  SessionTicket.swift
//  Windlass
//

import Foundation

/// A connection paired with the credentials that open it — everything `S3Service.retain`
/// needs to open (or reuse) a pooled session.
///
/// For an aggregate connection, a ticket names one member's standalone connection (see
/// `ConnectionMember.asConnection`), so the session it opens is keyed by the member's id.
/// Either way that session has a single endpoint, so calls made through it pass no member id.
nonisolated struct SessionTicket: Sendable {
    let connection: Connection
    let credentials: Credentials
}
