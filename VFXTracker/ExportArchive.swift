import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Uncompressed ZIP32, streamed to disk so video size does not determine RAM use.
enum ExportArchive {
    static func safeName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let clean = name.components(separatedBy:invalid).joined(separator:"-").trimmingCharacters(in:CharacterSet(charactersIn:" ."))
        return clean.isEmpty ? "Capture" : String(clean.prefix(100))
    }
    static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n); for _ in 0..<8 { c = (c & 1) == 1 ? (c >> 1) ^ 0xedb88320 : c >> 1 }; return c
    }
    static func zip(_ files: [(URL,String)], to url: URL) throws {
        let fm = FileManager.default
        guard fm.createFile(atPath:url.path,contents:nil) else { throw CocoaError(.fileWriteUnknown) }
        let out = try FileHandle(forWritingTo:url); defer { try? out.close() }
        var central = Data()
        func u16(_ n: UInt16) -> Data { var x = n.littleEndian; return Data(bytes:&x,count:2) }
        func u32(_ n: UInt32) -> Data { var x = n.littleEndian; return Data(bytes:&x,count:4) }
        func checked(_ n: UInt64) throws -> UInt32 { guard n < UInt64(UInt32.max) else { throw NSError(domain:"McTrack",code:1,userInfo:[NSLocalizedDescriptionKey:"Export exceeds the 4 GB ZIP limit."]) }; return UInt32(n) }
        for (file,path) in files {
            let name = Data(path.utf8); guard name.count < 65535 else { throw CocoaError(.fileWriteInvalidFileName) }
            let offset = try checked(out.offset())
            var header = Data()
            header.append(u32(0x04034b50))
            header.append(u16(20))
            header.append(u16(0x0808))
            header.append(u16(0))
            header.append(u16(0))
            header.append(u16(33))
            header.append(u32(0))
            header.append(u32(0))
            header.append(u32(0))
            header.append(u16(UInt16(name.count)))
            header.append(u16(0))
            header.append(name)
            try out.write(contentsOf:header)
            let input = try FileHandle(forReadingFrom:file); defer { try? input.close() }
            var crc = UInt32.max, size: UInt64 = 0
            while let chunk = try input.read(upToCount:1024*1024), !chunk.isEmpty {
                for byte in chunk { crc = crcTable[Int((crc ^ UInt32(byte)) & 255)] ^ (crc >> 8) }
                size += UInt64(chunk.count); _ = try checked(size); try out.write(contentsOf:chunk)
            }
            crc ^= UInt32.max; let n = try checked(size)
            var descriptor = Data()
            descriptor.append(u32(0x08074b50))
            descriptor.append(u32(crc))
            descriptor.append(u32(n))
            descriptor.append(u32(n))
            try out.write(contentsOf:descriptor)
            var record = Data()
            record.append(u32(0x02014b50))
            record.append(u16(20))
            record.append(u16(20))
            record.append(u16(0x0808))
            record.append(u16(0))
            record.append(u16(0))
            record.append(u16(33))
            record.append(u32(crc))
            record.append(u32(n))
            record.append(u32(n))
            record.append(u16(UInt16(name.count)))
            record.append(u16(0))
            record.append(u16(0))
            record.append(u16(0))
            record.append(u16(0))
            record.append(u32(0))
            record.append(u32(offset))
            record.append(name)
            central += record
        }
        let start = try checked(out.offset()); let length = try checked(UInt64(central.count)); guard files.count < 65535 else { throw CocoaError(.fileWriteUnknown) }
        try out.write(contentsOf:central)
        let count = UInt16(files.count)
        var endRecord = Data()
        endRecord.append(u32(0x06054b50))
        endRecord.append(u16(0))
        endRecord.append(u16(0))
        endRecord.append(u16(count))
        endRecord.append(u16(count))
        endRecord.append(u32(length))
        endRecord.append(u32(start))
        endRecord.append(u16(0))
        try out.write(contentsOf:endRecord)
        _ = try checked(out.offset())
    }
}
struct NativeFileShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems:[url],applicationActivities:nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
