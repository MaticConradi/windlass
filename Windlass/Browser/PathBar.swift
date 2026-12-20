//
//  PathBar.swift
//  Windlass
//

import SwiftUI

/// A Finder-like breadcrumb for the current location:
/// `Connection › bucket › folder › subfolder`. Each crumb navigates.
struct PathBar: View {
    let location: S3Location
    let connectionName: String
    let onNavigate: (S3Location) -> Void

    var body: some View {
        BreadcrumbBar(crumbs: crumbs)
    }

    private var crumbs: [Crumb] {
        // The buckets root holds no objects, so it navigates but never accepts a drop.
        var result = [
            Crumb(connectionName.isEmpty ? "Buckets" : connectionName,
                  systemImage: "server.rack",
                  isCurrent: location.isBucketsRoot) {
                onNavigate(S3Location(connectionID: location.connectionID))
            }
        ]

        guard let bucket = location.bucket else { return result }
        let bucketRoot = S3Location(connectionID: location.connectionID, bucket: bucket,
                                    memberID: location.memberID)
        result.append(
            Crumb(bucket, systemImage: "externaldrive", isCurrent: location.isBucketRoot,
                  dropDestination: bucketRoot) {
                onNavigate(bucketRoot)
            }
        )

        let target = { (prefix: String) in
            S3Location(connectionID: location.connectionID, bucket: bucket,
                       prefix: prefix, memberID: location.memberID)
        }
        result += Crumb.folderCrumbs(forPrefix: location.prefix, dropDestination: target) { prefix in
            onNavigate(target(prefix))
        }
        return result
    }
}
