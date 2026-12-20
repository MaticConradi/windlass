//
//  StorageClassTests.swift
//  WindlassTests
//

import Foundation
import SotoS3
import Testing
@testable import Windlass

/// The storage class a copy names so the new object stays where its source was — a request
/// that names none lands in the default class.
struct StorageClassTests {
    @Test(arguments: [
        ("STANDARD_IA", S3.StorageClass.standardIa),
        ("ONEZONE_IA", .onezoneIa),
        ("INTELLIGENT_TIERING", .intelligentTiering),
        ("GLACIER_IR", .glacierIr),
        ("GLACIER", .glacier),
        ("DEEP_ARCHIVE", .deepArchive),
        ("REDUCED_REDUNDANCY", .reducedRedundancy),
    ])
    func aClassChosenForTheObjectIsKept(name: String, storageClass: S3.StorageClass) {
        #expect(S3Service.storageClassToKeep(name) == storageClass)
    }

    @Test func theNameMatchesWhateverItsCase() {
        #expect(S3Service.storageClassToKeep("standard_ia") == .standardIa)
    }

    @Test func standardIsLeftToTheDefault() {
        // It *is* the default, so naming it would only change requests that already worked.
        #expect(S3Service.storageClassToKeep("STANDARD") == nil)
    }

    @Test(arguments: ["EXPRESS_ONEZONE", "OUTPOSTS", "SNOW", "FSX_ONTAP", "FSX_OPENZFS"])
    func aBucketTypesOnlyClassIsLeftToTheDefault(name: String) {
        // The default wherever it's valid — and naming it would have a copy into an ordinary
        // bucket refused.
        #expect(S3Service.storageClassToKeep(name) == nil)
    }

    @Test(arguments: [nil, "", "NONE", "NEARLINE", "COLD"] as [String?])
    func aMissingOrUnknownClassIsLeftToTheDefault(name: String?) {
        #expect(S3Service.storageClassToKeep(name) == nil)
    }
}
