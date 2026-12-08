import Darwin

enum Footprint {
    static func current() -> UInt64? {
        var info = task_vm_info()
        var count = mach_msg_type_number_t(
            UInt32(MemoryLayout<task_vm_info>.size) / UInt32(MemoryLayout<integer_t>.size),
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            task_info(
                mach_task_self_,
                task_flavor_t(TASK_VM_INFO),
                task_info_t(OpaquePointer(pointer)),
                &count,
            )
        }
        guard result == KERN_SUCCESS else { return nil }

        return info.phys_footprint
    }
}
