import Foundation
import UIKit
import ObjectiveC

/// Launch another app by bundle ID through the private
/// LSApplicationWorkspace route (no intermediate app, no Shortcuts flash),
/// with a URL-scheme fallback. Every attempt is recorded for diagnostics.
enum PrivateLaunch {
    struct Result {
        var success: Bool
        var method: String
    }

    static func workspaceClassExists() -> Bool {
        NSClassFromString("LSApplicationWorkspace") != nil
    }

    static func openSelectorExists() -> Bool {
        guard let cls = NSClassFromString("LSApplicationWorkspace") else { return false }
        let sel = NSSelectorFromString("openApplicationWithBundleID:")
        return cls.instancesRespond(to: sel)
    }

    @discardableResult
    static func open(bundleID: String, name: String, urlScheme: String) -> Result {
        var result = Result(success: false, method: "无可用方式")
        if !bundleID.isEmpty, openViaWorkspace(bundleID: bundleID) {
            result = Result(success: true, method: "Bundle ID 私有接口无跳转打开")
        } else if !urlScheme.isEmpty, let url = URL(string: urlScheme) {
            // Widget intents cannot always use UIApplication; this path is
            // mainly for in-app testing. The widget relies on the route above.
            #if WIDGETBOX_APP
            DispatchQueue.main.async {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
            #endif
            result = Result(success: true, method: "URL Scheme 打开（\(urlScheme)）")
        } else if !bundleID.isEmpty {
            result = Result(success: false, method: "Bundle ID 私有接口被系统拒绝，且未填 URL Scheme")
        }
        SharedStore.updateDiag { record in
            record.lastOpenBundleID = bundleID
            record.lastOpenName = name
            record.lastOpenMethod = result.method
            record.lastOpenSuccess = result.success
            record.lastOpenAt = Date()
        }
        return result
    }

    private static func openViaWorkspace(bundleID: String) -> Bool {
        guard let cls = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type else { return false }
        let defaultSel = NSSelectorFromString("defaultWorkspace")
        guard cls.responds(to: defaultSel),
              let workspace = cls.perform(defaultSel)?.takeUnretainedValue() as? NSObject else {
            return false
        }
        let openSel = NSSelectorFromString("openApplicationWithBundleID:")
        guard workspace.responds(to: openSel) else { return false }
        typealias OpenFn = @convention(c) (AnyObject, Selector, NSString) -> Bool
        let imp = workspace.method(for: openSel)
        let fn = unsafeBitCast(imp, to: OpenFn.self)
        return fn(workspace, openSel, bundleID as NSString)
    }
}
