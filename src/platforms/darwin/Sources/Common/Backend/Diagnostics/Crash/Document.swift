import Foundation
import KSCrashFilters
import Substrate

struct NativeDocument {
    private let root: [String: Any]
    private let report: [String: Any]
    private let system: [String: Any]
    private let crash: [String: Any]
    private let error: [String: Any]

    init(_ root: [String: Any]) {
        self.root = root
        report = root["report"] as? [String: Any] ?? [:]
        system = root["system"] as? [String: Any] ?? [:]
        crash = root["crash"] as? [String: Any] ?? [:]
        error = crash["error"] as? [String: Any] ?? [:]
    }

    var type: String {
        error["type"] as? String ?? ""
    }

    var isTermination: Bool {
        type == "termination" || type == "memory_termination"
    }

    var date: Date {
        guard let value = report["timestamp"] as? NSNumber else { return Date() }

        return Date(timeIntervalSince1970: value.doubleValue / 1_000_000)
    }

    var process: ProcessIdentity {
        ProcessIdentity(
            bundleID: system["CFBundleIdentifier"] as? String
                ?? Bundle.main.bundleIdentifier ?? "",
            name: system["process_name"] as? String ?? ProcessInfo.processInfo.processName,
            version: system["CFBundleShortVersionString"] as? String ?? "",
            buildVersion: system["CFBundleVersion"] as? String ?? "",
            osVersion: system["system_version"] as? String
                ?? ProcessInfo.processInfo.operatingSystemVersionString,
        )
    }

    var failure: FailureReport {
        FailureReport(
            type: type,
            name: exceptionName,
            reason: exceptionReason,
            threads: threadList,
            images: imageList,
            attribution: attributionReason,
            diagnosis: CrashReportFilterDoctor.diagnoseCrash(root),
        )
    }

    var attribution: TerminationAttribution? {
        guard let reason = error["termination_reason"] as? String else { return nil }

        return TerminationAttribution(
            date: date,
            reason: reason,
            bundleID: system["CFBundleIdentifier"] as? String,
            processName: system["process_name"] as? String,
        )
    }

    private var exceptionName: String {
        if error["hang"] != nil { return "Hang" }
        if let signal = error["signal"] as? [String: Any], let name = signal["name"] as? String {
            return name
        }
        if let mach = error["mach"] as? [String: Any], let name = mach["exception_name"] as? String {
            return name
        }
        if let exception = error["nsexception"] as? [String: Any],
           let name = exception["name"] as? String {
            return name
        }
        if let exception = error["cpp_exception"] as? [String: Any],
           let name = exception["name"] as? String {
            return name
        }
        return error["type"] as? String ?? "Unknown"
    }

    private var exceptionReason: String? {
        if let hang = error["hang"] as? [String: Any],
           let start = hang["hang_start_nanos"] as? NSNumber,
           let end = hang["hang_end_nanos"] as? NSNumber {
            let seconds = (end.doubleValue - start.doubleValue) / 1_000_000_000
            let tenths = (seconds * 10).rounded() / 10
            return "Main thread blocked for \(tenths) s"
        }
        if let exception = error["nsexception"] as? [String: Any] {
            return exception["reason"] as? String ?? exception["name"] as? String
        }
        if let exception = error["cpp_exception"] as? [String: Any] {
            return exception["reason"] as? String
        }
        if let mach = error["mach"] as? [String: Any] {
            let exception = mach["exception"] as? NSNumber
            let code = mach["code"] as? NSNumber
            let subcode = mach["subcode"] as? NSNumber
            let parts = [exception, code, subcode].compactMap { $0?.stringValue }
            return parts.isEmpty ? nil : "codes \(parts.joined(separator: ","))"
        }
        if let signal = error["signal"] as? [String: Any],
           let code = signal["code"] as? NSNumber,
           code.intValue != 0 {
            return "code \(code.intValue)"
        }
        return nil
    }

    private var attributionReason: String? {
        guard let exit = error["exit_reason"] as? [String: Any],
              let code = exit["code"] as? NSNumber
        else { return nil }

        return code.uint32Value == 0x8BAD_F00D ? "watchdog" : nil
    }

    private var threadList: [FailureEvidence.Thread] {
        let raw = crash["threads"] as? [[String: Any]] ?? []

        return raw.prefix(32).map { thread in
            let frames = (thread["backtrace"] as? [String: Any])?["contents"] as? [[String: Any]] ?? []
            return FailureEvidence.Thread(
                triggered: thread["crashed"] as? Bool ?? false,
                name: thread["dispatch_queue"] as? String,
                frames: frames.prefix(64).map { frame in
                    FailureEvidence.Frame(
                        symbol: frame["symbol_name"] as? String
                            ?? frame["object_name"] as? String
                            ?? address(frame["instruction_addr"]),
                        file: nil,
                        line: nil,
                        offset: nil,
                    )
                },
            )
        }
    }

    private var imageList: [FailureEvidence.Image] {
        let raw = root["binary_images"] as? [[String: Any]] ?? []

        return raw.prefix(256).compactMap { image in
            guard let path = image["name"] as? String else { return nil }

            return FailureEvidence.Image(
                uuid: image["uuid"] as? String,
                path: path,
                baseAddress: (image["image_addr"] as? NSNumber)?.uint64Value,
                size: (image["image_size"] as? NSNumber)?.uint64Value,
            )
        }
    }

    private func address(_ value: Any?) -> String {
        guard let number = value as? NSNumber else { return "???" }

        return "0x" + String(number.uint64Value, radix: 16)
    }
}
