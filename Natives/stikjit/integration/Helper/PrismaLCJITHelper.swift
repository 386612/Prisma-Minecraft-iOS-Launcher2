import Foundation

// LiveContainer Helper Process Support track (fork addition).
//
// Prisma's built-in JIT helper (PrismaJITHelper.appex) is an
// ExtensionFoundation app extension, which LiveContainer cannot launch for a
// guest app: LC hooks the classic NSExtension/PKHost discovery path and maps
// the guest's PlugIns appex (matched by bundle identifier) onto its own
// LiveProcess, where the guest appex executable is loaded and its entry
// point runs in a separate process.
//
// This file is the classic-format twin of PrismaJITHelper.swift: same
// StikJIT.enableJIT chain, but the entry point is an
// NSExtensionRequestHandling principal class reached through
// NSExtensionMain. The host side (StikDebugViewController) launches it with
// [NSExtension extensionWithIdentifier:] when running as an LC guest.
//
// Request parameters arrive in the input item's userInfo
// (targetPID: NSNumber, pairingData: base64 NSString). As a fallback in
// case input items are not forwarded intact, the host also writes
// Documents/PrismaLCJIT-request.plist in the guest container; the helper
// container lives at <guestContainer>/Extensions/<bundleID>, so the guest
// container is two levels up from NSHomeDirectory(). The result is both
// returned as a completion item and written to
// Documents/PrismaLCJIT-result.plist, which the host polls.

@_silgen_name("NSExtensionMain")
private func lcNSExtensionMain(_ argc: Int32,
                               _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

@objc(PrismaLCJITHelperPrincipal)
final class PrismaLCJITHelperPrincipal: NSObject, NSExtensionRequestHandling {

    private var context: NSExtensionContext?

    func beginRequest(with context: NSExtensionContext) {
        self.context = context
        let userInfo = (context.inputItems.first as? NSExtensionItem)?.userInfo ?? [:]
        var targetPID = (userInfo["targetPID"] as? NSNumber)?.int32Value ?? 0
        var pairingData: Data?
        if let b64 = userInfo["pairingData"] as? String {
            pairingData = Data(base64Encoded: b64)
        }
        if targetPID == 0 || pairingData == nil {
            if let request = Self.readRequestPlist() {
                if targetPID == 0 {
                    targetPID = (request["targetPID"] as? NSNumber)?.int32Value ?? 0
                }
                if pairingData == nil, let b64 = request["pairingData"] as? String {
                    pairingData = Data(base64Encoded: b64)
                }
            }
        }
        NSLog("[PrismaLCJIT] beginRequest pid=%d pairing=%d bytes",
              targetPID, pairingData?.count ?? 0)
        guard targetPID > 0, let pairing = pairingData, !pairing.isEmpty else {
            finish(success: false,
                   message: "[lc-helper] missing targetPID or pairing data in request")
            return
        }
        // StikJIT preparation/enable APIs are synchronous and blocking;
        // run them on a serial queue, never on the extension's main queue.
        DispatchQueue(label: "com.prisma-devs.prisma2.LCJITHelper").async { [weak self] in
            let (success, message) = Self.runEnableJIT(targetPID: targetPID,
                                                       pairingData: pairing)
            DispatchQueue.main.async {
                self?.finish(success: success, message: message)
            }
        }
    }

    private func finish(success: Bool, message: String) {
        NSLog("[PrismaLCJIT] finish success=%d message=%@", success ? 1 : 0, message)
        Self.writeResultPlist(success: success, message: message)
        let item = NSExtensionItem()
        item.userInfo = ["success": NSNumber(value: success), "message": message]
        context?.completeRequest(returningItems: [item], completionHandler: nil)
        context = nil
    }

    private static func guestContainerURL() -> URL {
        // Helper container: <guestContainer>/Extensions/<bundleID>
        URL(fileURLWithPath: NSHomeDirectory())
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func readRequestPlist() -> [String: Any]? {
        let url = guestContainerURL()
            .appendingPathComponent("Documents/PrismaLCJIT-request.plist")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(
            from: data, options: [], format: nil)) as? [String: Any]
    }

    private static func writeResultPlist(success: Bool, message: String) {
        let url = guestContainerURL()
            .appendingPathComponent("Documents/PrismaLCJIT-result.plist")
        let dict: [String: Any] = ["success": success, "message": message]
        if let data = try? PropertyListSerialization.data(
            fromPropertyList: dict, format: .binary, options: 0) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func runEnableJIT(targetPID: Int32,
                                     pairingData: Data) -> (Bool, String) {
        let manager = FileManager.default
        let root = manager.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PrismaJIT", isDirectory: true)
        let pairingURL = root.appendingPathComponent("pairingFile.plist")
        var lastStage = "init"
        do {
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            try pairingData.write(to: pairingURL, options: .atomic)
            defer { try? manager.removeItem(at: pairingURL) }

            let paths = DDIPaths.default(in: root)
            lastStage = "prepare(reachability/ddi)"
            try StikJIT.enableJIT(
                targetPID: targetPID,
                pairingFile: pairingURL,
                ddiPaths: paths,
                script: .universal,
                preparationProgress: { stage in
                    switch stage {
                    case .checkingReachability: lastStage = "check-reachability(LocalDevVPN 10.7.0.1:49152)"
                    case .checkingDDI: lastStage = "check-ddi"
                    case .downloadingDDI(let fraction, _): lastStage = String(format: "download-ddi(%.0f%%)", fraction * 100)
                    case .mountingDDI(let fraction): lastStage = String(format: "mount-ddi(%.0f%%)", fraction * 100)
                    case .verifyingDDI: lastStage = "verify-ddi"
                    case .ready: lastStage = "device-ready"
                    }
                    NSLog("[PrismaLCJIT] prepare: %@", lastStage)
                },
                progress: { line in
                    lastStage = "script: \(line)"
                    NSLog("[PrismaLCJIT] %@", line)
                })
            NSLog("[PrismaLCJIT] JIT enabled for pid %d", targetPID)
            return (true, "JIT enabled by the Prisma LC JIT Helper.")
        } catch {
            NSLog("[PrismaLCJIT] FAILED at stage '\(lastStage)': \(error)")
            return (false, "[\(lastStage)] \(error.localizedDescription)")
        }
    }
}

@main
struct PrismaLCJITHelperMain {
    static func main() {
        exit(lcNSExtensionMain(CommandLine.argc, CommandLine.unsafeArgv))
    }
}
