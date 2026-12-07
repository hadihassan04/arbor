import Foundation

/// Single-pass `getattrlistbulk(2)` directory reader shared by `DirectoryLoader`, `FolderSizer`, and `Indexer`.
enum BulkDir {
    struct Attributes: OptionSet {
        let rawValue: UInt8
        static let crtime   = Attributes(rawValue: 1 << 0)
        static let modtime  = Attributes(rawValue: 1 << 1)
        static let fndrInfo = Attributes(rawValue: 1 << 2)
        static let flags    = Attributes(rawValue: 1 << 3)
        static let dataLen  = Attributes(rawValue: 1 << 4)
        static let rsrcLen  = Attributes(rawValue: 1 << 5)
    }

    struct Entry {
        let namePtr: UnsafePointer<CChar>
        let type: fsobj_type_t
        let crtime: Double?
        let modtime: Double?
        let isAlias: Bool
        let hasBundleBit: Bool
        let flags: UInt32
        let dataLength: Int64
        let rsrcLength: Int64

        var isDir: Bool { type == VDIR.rawValue }
        var isHidden: Bool { namePtr[0] == 0x2E || (flags & UInt32(UF_HIDDEN)) != 0 }
        var isAppleDouble: Bool { namePtr[0] == 0x2E && namePtr[1] == 0x5F }
    }

    static let bufferSize = 256 * 1024

    static func makeAttrList(_ attrs: Attributes) -> attrlist {
        var req = attrlist()
        req.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        var common = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
        if attrs.contains(.crtime)   { common |= attrgroup_t(ATTR_CMN_CRTIME) }
        if attrs.contains(.modtime)  { common |= attrgroup_t(ATTR_CMN_MODTIME) }
        if attrs.contains(.fndrInfo) { common |= attrgroup_t(ATTR_CMN_FNDRINFO) }
        if attrs.contains(.flags)    { common |= attrgroup_t(ATTR_CMN_FLAGS) }
        req.commonattr = common
        var file: attrgroup_t = 0
        if attrs.contains(.dataLen) { file |= attrgroup_t(ATTR_FILE_DATALENGTH) }
        if attrs.contains(.rsrcLen) { file |= attrgroup_t(ATTR_FILE_RSRCLENGTH) }
        req.fileattr = file
        return req
    }

    /// Reads one kernel batch from `fd` into `buffer`, invoking `visit` for each entry.
    /// Returns the number of entries read (0 when done, -1 on error).
    @inline(__always)
    static func readBatch(fd: Int32, request: inout attrlist, buffer: UnsafeMutableRawPointer,
                          visit: (Entry) -> Void) -> Int32 {
        let count = getattrlistbulk(fd, &request, buffer, bufferSize, 0)
        guard count > 0 else { return count }
        var cursor = buffer
        for _ in 0..<count {
            var f = cursor + MemoryLayout<UInt32>.size
            let ret = f.load(as: attribute_set_t.self); f += MemoryLayout<attribute_set_t>.size
            let ref = f.load(as: attrreference_t.self)
            let namePtr = (f + Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
            f += MemoryLayout<attrreference_t>.size
            let type = f.load(as: fsobj_type_t.self); f += MemoryLayout<fsobj_type_t>.size

            var crtime: Double?
            if ret.commonattr & attrgroup_t(ATTR_CMN_CRTIME) != 0 {
                let ts = f.loadUnaligned(as: timespec.self); f += MemoryLayout<timespec>.size
                crtime = Double(ts.tv_sec) + Double(ts.tv_nsec) * 1e-9
            }
            var modtime: Double?
            if ret.commonattr & attrgroup_t(ATTR_CMN_MODTIME) != 0 {
                let ts = f.loadUnaligned(as: timespec.self); f += MemoryLayout<timespec>.size
                modtime = Double(ts.tv_sec) + Double(ts.tv_nsec) * 1e-9
            }
            var isAlias = false
            var hasBundleBit = false
            if ret.commonattr & attrgroup_t(ATTR_CMN_FNDRINFO) != 0 {
                let hi = f.load(fromByteOffset: 8, as: UInt8.self)
                isAlias = (hi & 0x80) != 0
                hasBundleBit = (hi & 0x20) != 0
                f += 32
            }
            var flags: UInt32 = 0
            if ret.commonattr & attrgroup_t(ATTR_CMN_FLAGS) != 0 {
                flags = f.loadUnaligned(as: UInt32.self); f += MemoryLayout<UInt32>.size
            }
            var dataLen: Int64 = 0
            if ret.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 {
                dataLen = f.loadUnaligned(as: off_t.self); f += MemoryLayout<off_t>.size
            }
            var rsrcLen: Int64 = 0
            if ret.fileattr & attrgroup_t(ATTR_FILE_RSRCLENGTH) != 0 {
                rsrcLen = f.loadUnaligned(as: off_t.self)
            }
            cursor += Int(cursor.load(as: UInt32.self))
            visit(Entry(namePtr: namePtr, type: type, crtime: crtime, modtime: modtime,
                        isAlias: isAlias, hasBundleBit: hasBundleBit, flags: flags,
                        dataLength: dataLen, rsrcLength: rsrcLen))
        }
        return count
    }
}
