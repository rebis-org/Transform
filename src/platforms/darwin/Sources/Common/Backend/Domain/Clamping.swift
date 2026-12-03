extension UInt64 {
    public func addingClamped(_ other: UInt64) -> UInt64 {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? .max : sum
    }
}

extension UInt64? {
    public func addingClamped(_ other: UInt64?) -> UInt64? {
        guard let self, let rhs = other else { return nil }

        return self.addingClamped(rhs)
    }
}
