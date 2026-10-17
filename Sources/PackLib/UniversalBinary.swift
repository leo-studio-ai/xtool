import Foundation

/// `lipo -create` for hosts without lipo: combines thin 64-bit Mach-O images into a
/// universal file laid out as Apple's lipo does (arm64 last, page-aligned slices).
package enum UniversalBinary {
    private static let cpuTypeX86_64: UInt32 = 0x0100_0007
    private static let cpuTypeARM64: UInt32 = 0x0100_000C

    package static func create(inputs: [URL], output: URL) throws {
        struct Slice {
            var data: Data
            var cpuType: UInt32
            var cpuSubtype: UInt32
            var alignment: UInt32
        }

        var slices = try inputs.map { url in
            let data = try Data(contentsOf: url)
            func word(_ offset: Int) -> UInt32 {
                data.count >= offset + 4
                    ? data[data.startIndex + offset..<data.startIndex + offset + 4]
                        .reversed().reduce(0) { $0 << 8 | UInt32($1) }
                    : 0
            }
            guard word(0) == 0xFEED_FACF else {
                throw StringError("\(url.path) is not a thin 64-bit Mach-O file")
            }
            let cpuType = word(4)
            // lipo aligns slices of linked images to the architecture's page size.
            let alignment: UInt32 = switch cpuType {
            case cpuTypeARM64: 14
            case cpuTypeX86_64: 12
            default: throw StringError("\(url.path): unsupported CPU type \(cpuType)")
            }
            return Slice(data: data, cpuType: cpuType, cpuSubtype: word(8), alignment: alignment)
        }
        guard Set(slices.map { [$0.cpuType, $0.cpuSubtype] }).count == slices.count else {
            throw StringError("Universal binary inputs share an architecture")
        }
        slices.sort { lhs, rhs in
            if lhs.cpuType == rhs.cpuType { return lhs.cpuSubtype < rhs.cpuSubtype }
            if lhs.cpuType == cpuTypeARM64 { return false }
            if rhs.cpuType == cpuTypeARM64 { return true }
            return lhs.alignment < rhs.alignment
        }

        var header = Data()
        func append(_ value: UInt32) {
            withUnsafeBytes(of: value.bigEndian) { header.append(contentsOf: $0) }
        }
        append(0xCAFE_BABE)
        append(UInt32(slices.count))

        var body = Data()
        var offset = 8 + 20 * slices.count
        for slice in slices {
            let align = 1 << Int(slice.alignment)
            offset = (offset + align - 1) / align * align
            guard offset + slice.data.count <= UInt32.max else {
                throw StringError("Universal binary exceeds 4 GiB")
            }
            append(slice.cpuType)
            append(slice.cpuSubtype)
            append(UInt32(offset))
            append(UInt32(slice.data.count))
            append(slice.alignment)
            body.append(Data(count: offset - 8 - 20 * slices.count - body.count))
            body.append(slice.data)
            offset += slice.data.count
        }
        try (header + body).write(to: output, options: .atomic)
        if let first = inputs.first,
           let permissions = try FileManager.default.attributesOfItem(atPath: first.path)[.posixPermissions] {
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: output.path)
        }
    }
}
