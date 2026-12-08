import ModsABI

enum ModsHandshake {
    static var request: ModsRequest {
        ModsRequest(
            capability: ModsControl.capability,
            method: ModsControl.hello.rawValue,
            id: 0,
            payload: ModsHello(
                abi: ModsABI.version,
                hostVersion: ModsHostVersion.host,
                capabilities: ModsABI.active.map { id in
                    let descriptor = ModsABI.capability(id)
                    return ModsCapabilityRef(capability: descriptor.name, version: descriptor.version)
                },
            ).tree,
        )
    }
}

enum ModsControlRequest {
    static let shutdown = ModsRequest(
        capability: ModsControl.capability,
        method: ModsControl.shutdown.rawValue,
        id: 0,
    )
}
