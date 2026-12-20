//
//  CredentialsTests.swift
//  WindlassTests
//

import Foundation
import Testing
@testable import Windlass

struct CredentialsTests {

    // An empty sessionToken normalizes to nil even when decoded.
    @Test func emptySessionTokenDecodesAsNil() throws {
        let json = """
        { "accessKeyID": "AKIA", "secretAccessKey": "secret", "sessionToken": "" }
        """.data(using: .utf8)!
        let creds = try JSONDecoder().decode(Credentials.self, from: json)
        #expect(creds.sessionToken == nil)
    }

    @Test func presentSessionTokenSurvivesDecode() throws {
        let json = """
        { "accessKeyID": "AKIA", "secretAccessKey": "secret", "sessionToken": "tok" }
        """.data(using: .utf8)!
        let creds = try JSONDecoder().decode(Credentials.self, from: json)
        #expect(creds.sessionToken == "tok")
    }

    // isComplete trims the secret too.
    @Test func whitespaceSecretIsNotComplete() {
        let creds = Credentials(accessKeyID: "AKIA", secretAccessKey: "   ")
        #expect(!creds.isComplete)
    }

    @Test func realCredentialsAreComplete() {
        let creds = Credentials(accessKeyID: "AKIA", secretAccessKey: "secret")
        #expect(creds.isComplete)
    }

    @Test func trimmedStripsWhitespaceFromEveryField() {
        let trimmed = Credentials(accessKeyID: " AKIA \n", secretAccessKey: "\tsecret ",
                                  sessionToken: "  tok  ").trimmed
        #expect(trimmed.accessKeyID == "AKIA")
        #expect(trimmed.secretAccessKey == "secret")
        #expect(trimmed.sessionToken == "tok")
    }

    @Test func trimmedNormalizesAWhitespaceOnlyTokenToNil() {
        let creds = Credentials(accessKeyID: "AKIA", secretAccessKey: "secret", sessionToken: "   ")
        #expect(creds.trimmed.sessionToken == nil)
    }
}
