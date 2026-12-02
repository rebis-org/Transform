import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            registryEnabled: true,
            defaultSwiftVersion: "6.4",
            projectFormat: .xcproj,
        ),
    ),
)
