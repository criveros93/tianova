import Compression
import Foundation
import zlib

public enum OOXMLError: LocalizedError, Equatable {
    case notAZip, encrypted, corrupt(String), unsupported(String), tooLarge

    public var errorDescription: String? {
        switch self {
        case .notAZip: return "El archivo no es un documento válido."
        case .encrypted: return "El documento está protegido con contraseña o usa un formato antiguo de Office."
        case .corrupt(let d): return "El documento está dañado (\(d))."
        case .unsupported(let d): return "El documento usa una variante no compatible (\(d))."
        case .tooLarge: return "El contenido del documento es demasiado grande."
        }
    }
}

/// Lector y escritor ZIP mínimo (métodos «stored» y «deflate», sin ZIP64).
public struct ZipArchive {
    public private(set) var names: [String] = []
    private var entries: [String: Data] = [:]

    /// Límite del contenido descomprimido, contra archivos ZIP maliciosos.
    static let maxTotalSize = 512 * 1024 * 1024

    public init() {}

    public subscript(name: String) -> Data? {
        get { entries[name] }
        set {
            if newValue == nil { names.removeAll { $0 == name } }
            else if entries[name] == nil { names.append(name) }
            entries[name] = newValue
        }
    }

    public init(data: Data) throws {
        let b = [UInt8](data)
        if b.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { throw OOXMLError.encrypted }
        guard b.count >= 22, b[0] == 0x50, b[1] == 0x4B else { throw OOXMLError.notAZip }

        func u16(_ i: Int) throws -> Int {
            guard i >= 0, i + 2 <= b.count else { throw OOXMLError.corrupt("ZIP truncado") }
            return Int(b[i]) | Int(b[i + 1]) << 8
        }
        func u32(_ i: Int) throws -> Int { try u16(i) | u16(i + 2) << 16 }

        var end = b.count - 22
        let lowest = max(0, end - 65_535)
        while end >= lowest, try u32(end) != 0x0605_4B50 { end -= 1 }
        guard end >= lowest else { throw OOXMLError.corrupt("sin directorio ZIP") }

        let count = try u16(end + 10)
        var p = try u32(end + 16)
        if count == 0xFFFF || p == 0xFFFF_FFFF { throw OOXMLError.unsupported("ZIP64") }

        var total = 0
        for _ in 0..<count {
            guard try u32(p) == 0x0201_4B50 else { throw OOXMLError.corrupt("directorio ZIP") }
            let flags = try u16(p + 8), method = try u16(p + 10), crc = try u32(p + 16)
            let packed = try u32(p + 20), size = try u32(p + 24)
            let nameLen = try u16(p + 28), extra = try u16(p + 30), comment = try u16(p + 32)
            let local = try u32(p + 42)
            guard p + 46 + nameLen <= b.count else { throw OOXMLError.corrupt("nombre ZIP") }
            let name = String(decoding: b[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            p += 46 + nameLen + extra + comment
            if name.hasSuffix("/") { continue }
            if flags & 1 != 0 { throw OOXMLError.encrypted }

            total += size
            guard total <= Self.maxTotalSize else { throw OOXMLError.tooLarge }
            let start = try local + 30 + u16(local + 26) + u16(local + 28)
            guard start + packed <= b.count else { throw OOXMLError.corrupt(name) }
            let raw = Data(b[start..<(start + packed)])

            let content: Data
            switch method {
            case 0: content = raw
            case 8: content = try Self.inflate(raw, size: size, name: name)
            default: throw OOXMLError.unsupported("compresión ZIP \(method)")
            }
            guard content.count == size, Self.crc(content) == UInt32(crc) else { throw OOXMLError.corrupt(name) }
            self[name] = content
        }
    }

    public func serialized() -> Data {
        var out = Data(), directory = Data()
        func le(_ v: Int, _ n: Int) -> Data { Data((0..<n).map { UInt8((v >> ($0 * 8)) & 0xFF) }) }
        for name in names {
            let content = entries[name]!, nameData = Data(name.utf8)
            let deflated = Self.deflate(content)
            let body = deflated ?? content
            // versión, bandera UTF-8, método, hora, fecha (1980-01-01), CRC, tamaños, nombre, extra
            var common = le(20, 2) + le(0x0800, 2) + le(deflated == nil ? 0 : 8, 2)
            common += le(0, 2) + le(0x21, 2) + le(Int(Self.crc(content)), 4)
            common += le(body.count, 4) + le(content.count, 4) + le(nameData.count, 2) + le(0, 2)
            directory += le(0x0201_4B50, 4) + le(20, 2) + common
            directory += le(0, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(out.count, 4) + nameData
            out += le(0x0403_4B50, 4) + common + nameData + body
        }
        let offset = out.count
        out += directory
        out += le(0x0605_4B50, 4) + le(0, 4) + le(names.count, 2) + le(names.count, 2)
        out += le(directory.count, 4) + le(offset, 4) + le(0, 2)
        return out
    }

    private static func crc(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { UInt32(crc32_z(0, $0.bindMemory(to: Bytef.self).baseAddress, $0.count)) }
    }

    private static func inflate(_ data: Data, size: Int, name: String) throws -> Data {
        if size == 0 { return Data() }
        var out = Data(count: size)
        let n = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src -> Int in
                guard let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                                 s, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n == size else { throw OOXMLError.corrupt(name) }
        return out
    }

    /// Devuelve nil cuando comprimir no reduce el tamaño.
    private static func deflate(_ data: Data) -> Data? {
        guard data.count > 64 else { return nil }
        var out = Data(count: data.count)
        let n = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        return n == 0 ? nil : out.prefix(n)
    }
}
