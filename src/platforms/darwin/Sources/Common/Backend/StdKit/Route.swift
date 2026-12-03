internal import kernel

// GENERATED from src/common/pipeline/sources/vocabulary/formats.pkl.
// Do not edit by hand.

extension ArchiveContainer {
    static let zip = Self(
        name: "zip",
        profile: .zipProfile,
        kernelFormat: KERNEL_FORMAT_ZIP,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: true,
        editable: true,
    )

    static let tar = Self(
        name: "tar",
        profile: .tarProfile,
        kernelFormat: KERNEL_FORMAT_TAR,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: true,
        editable: true,
    )

    static let tgz = Self(
        name: "tar",
        profile: .tarProfile,
        kernelFormat: KERNEL_FORMAT_TAR,
        wrapping: .flate(.gzip),
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: false,
        editable: false,
    )

    static let tbz2 = Self(
        name: "tar",
        profile: .tarProfile,
        kernelFormat: KERNEL_FORMAT_TAR,
        wrapping: .codec(.bzip2),
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: false,
        editable: false,
    )

    static let txz = Self(
        name: "tar",
        profile: .tarProfile,
        kernelFormat: KERNEL_FORMAT_TAR,
        wrapping: .codec(.xz),
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: false,
        editable: false,
    )

    static let tzst = Self(
        name: "tar",
        profile: .tarProfile,
        kernelFormat: KERNEL_FORMAT_TAR,
        wrapping: .codec(.zstd),
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: false,
        editable: false,
    )

    static let sevenZip = Self(
        name: "7z",
        profile: .sevenZipProfile,
        kernelFormat: KERNEL_FORMAT_SEVENZIP,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: true,
        editable: false,
    )

    static let rar = Self(
        name: "rar",
        profile: .rarProfile,
        kernelFormat: KERNEL_FORMAT_RAR,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: true,
        editable: false,
    )

    static let cpio = Self(
        name: "cpio",
        profile: .cpioProfile,
        kernelFormat: KERNEL_FORMAT_CPIO,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: false,
        splitCreation: false,
        editable: false,
    )

    static let xar = Self(
        name: "xar",
        profile: .xarProfile,
        kernelFormat: KERNEL_FORMAT_XAR,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: true,
        splitCreation: false,
        editable: false,
    )

    static let pkg = Self(
        name: "pkg",
        profile: .pkgProfile,
        kernelFormat: KERNEL_FORMAT_PKG,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: true,
        splitCreation: false,
        editable: false,
    )

    static let xip = Self(
        name: "xip",
        profile: .xipProfile,
        kernelFormat: KERNEL_FORMAT_XIP,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: true,
        splitCreation: false,
        editable: false,
    )

    static let wim = Self(
        name: "wim",
        profile: .wimProfile,
        kernelFormat: KERNEL_FORMAT_WIM,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: true,
        splitCreation: true,
        editable: false,
    )

    static let squashfs = Self(
        name: "squashfs",
        profile: .squashfsProfile,
        kernelFormat: KERNEL_FORMAT_SQUASHFS,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: true,
        splitCreation: false,
        editable: false,
    )

    static let iso = Self(
        name: "iso",
        profile: .isoProfile,
        kernelFormat: KERNEL_FORMAT_ISO,
        wrapping: nil,
        readsThroughKernel: true,
        forwardsListing: false,
        splitCreation: false,
        editable: false,
    )

    static let dwarfs = Self(
        name: "dwarfs",
        profile: .dwarfsProfile,
        kernelFormat: KERNEL_FORMAT_DWARFS,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: true,
        splitCreation: false,
        editable: false,
    )

    static let apfs = Self(
        name: "apfs",
        profile: .apfsProfile,
        kernelFormat: KERNEL_FORMAT_APFS,
        wrapping: nil,
        readsThroughKernel: false,
        forwardsListing: true,
        splitCreation: false,
        editable: false,
    )
}

extension Format {
    var route: FormatRoute {
        switch self {
        case .apfs:
            .container(.apfs)

        case .bcj:
            .payload(PayloadCodec(codec: .bcj))

        case .bcj2:
            .payload(PayloadCodec(codec: .bcj2))

        case .brotli:
            .payload(PayloadCodec(codec: .brotli))

        case .bzip2:
            .payload(PayloadCodec(codec: .bzip2))

        case .cpio:
            .container(.cpio)

        case .deflate:
            .payload(PayloadCodec(codec: .flate))

        case .delta:
            .payload(PayloadCodec(codec: .delta))

        case .dwarfs:
            .container(.dwarfs)

        case .gzip:
            .payload(PayloadCodec(codec: .flate, container: .gzip))

        case .iso:
            .container(.iso)

        case .lz4:
            .payload(PayloadCodec(codec: .lz4))

        case .lzma:
            .payload(PayloadCodec(codec: .lzma))

        case .lzma2:
            .payload(PayloadCodec(codec: .lzma2))

        case .lzo:
            .payload(PayloadCodec(codec: .lzo))

        case .pkg:
            .container(.pkg)

        case .ppmd:
            .payload(PayloadCodec(codec: .ppmd))

        case .rar:
            .container(.rar)

        case .sevenZip:
            .container(.sevenZip)

        case .squashfs:
            .container(.squashfs)

        case .tar:
            .container(.tar)

        case .tbz2:
            .container(.tbz2)

        case .tgz:
            .container(.tgz)

        case .txz:
            .container(.txz)

        case .tzst:
            .container(.tzst)

        case .wim:
            .container(.wim)

        case .xar:
            .container(.xar)

        case .xip:
            .container(.xip)

        case .xz:
            .payload(PayloadCodec(codec: .xz))

        case .zip:
            .container(.zip)

        case .zlib:
            .payload(PayloadCodec(codec: .zlib))

        case .zstd:
            .payload(PayloadCodec(codec: .zstd))
        }
    }
}
