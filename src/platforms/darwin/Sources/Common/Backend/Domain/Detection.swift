internal import kernel

extension Format {
    static func detected(name: String) -> Self? {
        var kind: kernel_name_kind = KERNEL_NAME_KIND_NONE
        let status = unsafe name.withKernelSlice { slice in
            unsafe kernel_name_kind_detect(slice, &kind)
        }
        guard status == KERNEL_STATUS_OK, kind != KERNEL_NAME_KIND_NONE else { return nil }

        let wireName = unsafe String(cString: kernel_name_kind_wire_name(kind))
        return Format(rawValue: wireName)
    }

    public var listingReportsEntryEncryption: Bool {
        self == .zip || self == .rar
    }
}
