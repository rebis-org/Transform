public import Foundation

public enum Signature {
    public static func format(from data: Data) -> Format? {
        let view = data.span.extracting(first: window)
        return MagicSignature.table.first { $0.matches(view) }?.format
    }

    public static let window = MagicSignature.table.map(\.reach).max() ?? 0
}

private struct MagicSignature {
    let offset: Int
    let magic: [UInt8]
    let format: Format

    var reach: Int {
        offset + magic.count
    }

    static let table: [Self] = [
        Self(offset: 0, magic: [0x50, 0x4B, 0x03, 0x04], format: .zip),
        Self(offset: 0, magic: [0x50, 0x4B, 0x05, 0x06], format: .zip),
        Self(offset: 0, magic: [0x50, 0x4B, 0x07, 0x08], format: .zip),
        Self(offset: 0, magic: [0x1F, 0x8B], format: .gzip),
        Self(offset: 257, magic: [0x75, 0x73, 0x74, 0x61, 0x72], format: .tar),
        Self(offset: 0, magic: [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00], format: .xz),
        Self(offset: 0, magic: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C], format: .sevenZip),
        Self(offset: 0, magic: [0x28, 0xB5, 0x2F, 0xFD], format: .zstd),
        Self(offset: 0, magic: [0x5D, 0x00, 0x00], format: .lzma),
        Self(offset: 0, magic: [0x78, 0x01], format: .zlib),
        Self(offset: 0, magic: [0x78, 0x9C], format: .zlib),
        Self(offset: 0, magic: [0x78, 0xDA], format: .zlib),
        Self(offset: 0, magic: [0x52, 0x61, 0x72, 0x21], format: .rar),
        Self(offset: 0, magic: [0x30, 0x37, 0x30, 0x37, 0x30, 0x31], format: .cpio),
        Self(offset: 0, magic: [0x30, 0x37, 0x30, 0x37, 0x30, 0x32], format: .cpio),
        Self(offset: 0, magic: [0x30, 0x37, 0x30, 0x37, 0x30, 0x37], format: .cpio),
        Self(offset: 0, magic: [0xC7, 0x71], format: .cpio),
        Self(offset: 0, magic: [0x71, 0xC7], format: .cpio),
        Self(offset: 32_768, magic: [0x01, 0x43, 0x44, 0x30, 0x30, 0x31], format: .iso),
        Self(offset: 0, magic: [0x4D, 0x53, 0x57, 0x49, 0x4D, 0x00, 0x00, 0x00], format: .wim),
        Self(offset: 0, magic: [0x68, 0x73, 0x71, 0x73], format: .squashfs),
        Self(offset: 0, magic: [0x44, 0x57, 0x41, 0x52, 0x46, 0x53], format: .dwarfs),
        Self(offset: 0, magic: [0x4E, 0x58, 0x53, 0x42], format: .apfs),
        Self(offset: 0, magic: [0x42, 0x5A, 0x68], format: .bzip2),
        Self(offset: 0, magic: [0x04, 0x22, 0x4D, 0x18], format: .lz4),
    ]

    func matches(_ bytes: Span<UInt8>) -> Bool {
        guard bytes.count >= reach else { return false }

        for index in magic.indices where bytes[offset + index] != magic[index] {
            return false
        }
        return true
    }
}
