//
//  ProviderCatalog.swift
//  Windlass
//
//  The catalog of known S3-compatible providers. Mirrors the provider list
//  supported by rclone's S3 backend. Providers with a clean region→endpoint
//  template get a region picker and an auto-derived endpoint; everything else
//  takes the endpoint the provider issued, pasted by the user (rclone does the
//  same — most of its providers ask you to enter/select an endpoint).
//

import Foundation

nonisolated extension ProviderPreset {
    /// A known catalog provider by id, or `nil` if the id isn't in the catalog.
    static func known(id: String) -> ProviderPreset? {
        byID[id]
    }

    /// Resolves a persisted provider id. A known id returns its catalog entry; an
    /// unknown id (renamed/removed provider) returns a placeholder that *preserves*
    /// the original id (so it round-trips and recovers if the provider returns) and
    /// is flagged `isKnown == false` so the UI can warn instead of silently
    /// repointing the connection to `.custom`.
    static func resolved(id: String) -> ProviderPreset {
        known(id: id) ?? unresolved(id: id)
    }

    /// Placeholder for a persisted-but-unknown provider id. Mirrors `.custom`'s
    /// permissive rules so the connection stays usable if it has a custom host, but
    /// keeps the original id and marks itself unresolved.
    static func unresolved(id: String) -> ProviderPreset {
        let base = custom
        return ProviderPreset(
            id: id,
            displayName: "\(id) (unavailable)",
            symbolName: base.symbolName,
            endpointRule: base.endpointRule,
            regionMode: base.regionMode,
            regions: base.regions,
            defaultRegion: base.defaultRegion,
            fixedSigningRegion: base.fixedSigningRegion,
            defaultAddressing: base.defaultAddressing,
            supportsPerBucketRegion: base.supportsPerBucketRegion,
            supportsAggregate: base.supportsAggregate,
            hostPrompt: base.hostPrompt,
            docHint: base.docHint,
            isKnown: false
        )
    }

    /// Default `.create` provider.
    static let aws = known(id: "awsS3") ?? custom
    /// The generic S3-compatible entry, and the fallback for unknown persisted ids.
    static let custom = all.first { $0.id == "custom" } ?? all[0]

    /// Providers visible in the New Connection picker on first launch. The rest
    /// are installed but hidden until enabled in Settings → Providers.
    static let defaultEnabledIDs: Set<String> = [
        "awsS3", "cloudflareR2", "backblazeB2", "wasabi", "digitalOcean",
        "linode", "scaleway", "idriveE2", "synologyC2", "megaS4", "minio", "gcs",
    ]

    /// The catalog keyed by id, for constant-time lookup on every connection decode.
    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    /// A provider whose endpoint the user pastes (per-account or self-hosted), with the
    /// shape nearly all of them share: a free-text region and path-style addressing.
    private static func pastedEndpoint(
        id: String, displayName: String, symbolName: String = "cloud",
        defaultRegion: String = "us-east-1", hostPrompt: String, docHint: String? = nil
    ) -> ProviderPreset {
        ProviderPreset(
            id: id, displayName: displayName, symbolName: symbolName,
            endpointRule: .userEndpoint, regionMode: .editable,
            defaultRegion: defaultRegion, defaultAddressing: .path,
            hostPrompt: hostPrompt, docHint: docHint
        )
    }

    /// The full provider catalog. Order here is the display order.
    static let all: [ProviderPreset] = [
        // MARK: Managed providers with derivable endpoints

        ProviderPreset(
            id: "awsS3", displayName: "Amazon S3", symbolName: "cloud",
            endpointRule: .awsManaged, regionMode: .perBucketAuto,
            regions: RegionInfo.aws, defaultRegion: "us-east-1",
            supportsPerBucketRegion: true
        ),
        ProviderPreset(
            id: "cloudflareR2", displayName: "Cloudflare R2", symbolName: "cloud.bolt",
            endpointRule: .account("https://{account}.r2.cloudflarestorage.com"),
            regionMode: .fixed, regions: RegionInfo.r2, defaultRegion: "auto"
        ),
        ProviderPreset(
            id: "backblazeB2", displayName: "Backblaze B2", symbolName: "flame",
            endpointRule: .region("https://s3.{region}.backblazeb2.com"),
            regionMode: .picker, regions: RegionInfo.backblaze,
            supportsPerBucketRegion: true
        ),
        ProviderPreset(
            id: "wasabi", displayName: "Wasabi", symbolName: "leaf",
            endpointRule: .region("https://s3.{region}.wasabisys.com"),
            regionMode: .picker, regions: RegionInfo.wasabi, defaultRegion: "us-east-1",
            supportsPerBucketRegion: true
        ),
        ProviderPreset(
            id: "digitalOcean", displayName: "DigitalOcean Spaces", symbolName: "drop",
            endpointRule: .region("https://{region}.digitaloceanspaces.com"),
            regionMode: .picker, regions: RegionInfo.digitalOcean, defaultRegion: "nyc3"
        ),
        ProviderPreset(
            id: "linode", displayName: "Linode Object Storage", symbolName: "cloud",
            endpointRule: .region("https://{region}.linodeobjects.com"),
            regionMode: .picker, regions: RegionInfo.linode, defaultRegion: "us-east-1"
        ),
        ProviderPreset(
            id: "scaleway", displayName: "Scaleway", symbolName: "cloud",
            endpointRule: .region("https://s3.{region}.scw.cloud"),
            regionMode: .picker, regions: RegionInfo.scaleway, defaultRegion: "fr-par"
        ),
        ProviderPreset(
            id: "megaS4", displayName: "MEGA S4", symbolName: "m.square",
            endpointRule: .region("https://s3.{region}.megas4.com"),
            regionMode: .picker, regions: RegionInfo.mega, defaultRegion: "eu-amsterdam"
        ),
        ProviderPreset(
            id: "synologyC2", displayName: "Synology C2", symbolName: "externaldrive.connected.to.line.below",
            endpointRule: .region("https://{region}.s3.synologyc2.net"),
            regionMode: .picker, regions: RegionInfo.synology, defaultRegion: "us-001",
            fixedSigningRegion: "us-east-1", supportsAggregate: true
        ),

        // MARK: Paste-the-endpoint providers (per-account or self-hosted)

        ProviderPreset(
            id: "idriveE2", displayName: "IDrive e2", symbolName: "externaldrive.badge.icloud",
            endpointRule: .userEndpoint, regionMode: .impliedByEndpoint,
            defaultRegion: "us-east-1", defaultAddressing: .path,
            supportsAggregate: true,
            hostPrompt: "e.g. v1e8.da.idrivee2-17.com",
            docHint: "Paste the endpoint shown in your IDrive e2 dashboard."
        ),
        pastedEndpoint(id: "minio", displayName: "MinIO", symbolName: "server.rack",
                       hostPrompt: "e.g. minio.local:9000"),
        pastedEndpoint(id: "ceph", displayName: "Ceph", symbolName: "server.rack",
                       hostPrompt: "e.g. ceph.example.com"),
        pastedEndpoint(id: "seaweedFS", displayName: "SeaweedFS", symbolName: "server.rack",
                       hostPrompt: "e.g. localhost:8333"),
        pastedEndpoint(id: "rcloneServe", displayName: "Rclone Serve S3", symbolName: "server.rack",
                       hostPrompt: "e.g. localhost:8080"),
        pastedEndpoint(id: "gcs", displayName: "Google Cloud Storage",
                       defaultRegion: "auto", hostPrompt: "storage.googleapis.com",
                       docHint: "Requires an HMAC key (access key + secret) from Cloud Storage settings."),
        pastedEndpoint(id: "storj", displayName: "Storj", symbolName: "network",
                       hostPrompt: "gateway.storjshare.io"),
        pastedEndpoint(id: "lyveCloud", displayName: "Seagate Lyve Cloud", symbolName: "externaldrive",
                       hostPrompt: "e.g. s3.us-east-1.lyvecloud.seagate.com"),
        pastedEndpoint(id: "dreamhost", displayName: "DreamObjects", symbolName: "moon.stars",
                       hostPrompt: "objects-us-east-1.dream.io"),
        pastedEndpoint(id: "ionos", displayName: "IONOS Cloud",
                       defaultRegion: "eu-central-1", hostPrompt: "e.g. s3-eu-central-1.ionoscloud.com"),
        pastedEndpoint(id: "qiniu", displayName: "Qiniu Kodo",
                       defaultRegion: "cn-east-1", hostPrompt: "e.g. s3-cn-east-1.qiniucs.com"),
        pastedEndpoint(id: "arvanCloud", displayName: "ArvanCloud",
                       defaultRegion: "ir-thr-at1", hostPrompt: "e.g. s3.ir-thr-at1.arvanstorage.ir"),
        pastedEndpoint(id: "huaweiOBS", displayName: "Huawei OBS",
                       defaultRegion: "af-south-1", hostPrompt: "e.g. obs.af-south-1.myhuaweicloud.com"),
        pastedEndpoint(id: "chinaMobile", displayName: "China Mobile ECloud",
                       defaultRegion: "wuxi1", hostPrompt: "e.g. eos-wuxi-1.cmecloud.cn"),
        pastedEndpoint(id: "netease", displayName: "NetEase NOS",
                       hostPrompt: "e.g. nos-eastchina1.126.net"),
        pastedEndpoint(id: "outscale", displayName: "OUTSCALE",
                       defaultRegion: "eu-west-2", hostPrompt: "e.g. oos.eu-west-2.outscale.com"),
        pastedEndpoint(id: "petabox", displayName: "Petabox", symbolName: "shippingbox",
                       hostPrompt: "e.g. s3.petabox.io"),
        pastedEndpoint(id: "rackcorp", displayName: "RackCorp", symbolName: "server.rack",
                       defaultRegion: "global", hostPrompt: "e.g. s3.rackcorp.com"),
        pastedEndpoint(id: "selectel", displayName: "Selectel",
                       defaultRegion: "ru-1", hostPrompt: "e.g. s3.ru-1.storage.selcloud.ru"),
        pastedEndpoint(id: "stackpath", displayName: "StackPath",
                       defaultRegion: "us-east-2", hostPrompt: "e.g. s3.us-east-2.stackpathstorage.com"),
        pastedEndpoint(id: "alibaba", displayName: "Alibaba Cloud OSS",
                       hostPrompt: "e.g. oss-cn-hangzhou.aliyuncs.com"),
        pastedEndpoint(id: "tencentCOS", displayName: "Tencent COS",
                       hostPrompt: "e.g. cos.ap-guangzhou.myqcloud.com"),
        pastedEndpoint(id: "ibmCOS", displayName: "IBM Cloud Object Storage",
                       defaultRegion: "us-standard", hostPrompt: "e.g. s3.us-south.cloud-object-storage.appdomain.cloud"),
        pastedEndpoint(id: "liara", displayName: "Liara",
                       hostPrompt: "storage.iran.liara.space"),
        pastedEndpoint(id: "leviia", displayName: "Leviia",
                       hostPrompt: "s3.leviia.com"),
        pastedEndpoint(id: "magalu", displayName: "Magalu",
                       defaultRegion: "br-se1", hostPrompt: "e.g. br-se1.magaluobjects.com"),

        // MARK: Anything else

        pastedEndpoint(id: "custom", displayName: "Custom / S3-compatible", symbolName: "server.rack",
                       hostPrompt: "e.g. minio.local:9000"),
    ]
}
