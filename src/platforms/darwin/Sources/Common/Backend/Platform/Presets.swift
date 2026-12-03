// GENERATED from src/common/pipeline/sources/rules/exclusions.pkl.
// Do not edit by hand.

enum RulePresets {
    static let macOSRules: [Exclusions.Rule] = [
        Exclusions.Rule(name: "DS_Store files", pattern: #"(^|/)\.DS_Store$"#),
        Exclusions.Rule(name: "macOS resource-fork directory", pattern: #"^__MACOSX(/|$)"#),
        Exclusions.Rule(name: "AppleDouble directory", pattern: #"(^|/)\.AppleDouble(/|$)"#),
        Exclusions.Rule(name: "Spotlight index", pattern: #"(^|/)\.Spotlight-V100(/|$)"#),
        Exclusions.Rule(name: "Trash on volumes", pattern: #"(^|/)\.Trashes(/|$)"#),
        Exclusions.Rule(name: "FSEvents database", pattern: #"(^|/)\.fseventsd(/|$)"#),
        Exclusions.Rule(name: "Temporary items", pattern: #"(^|/)\.TemporaryItems(/|$)"#),
        Exclusions.Rule(name: "Document revisions", pattern: #"(^|/)\.DocumentRevisions-V100(/|$)"#),
        Exclusions.Rule(name: "APDisk metadata", pattern: #"(^|/)\.apdisk$"#),
        Exclusions.Rule(name: "Volume icon", pattern: #"(^|/)\.VolumeIcon\.icns$"#),
        Exclusions.Rule(name: "Custom folder icon", pattern: #"(^|/)Icon\r$"#),
    ]
}
