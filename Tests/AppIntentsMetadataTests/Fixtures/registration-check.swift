// Asks macOS's App Intents registry (linkd, via the private LinkServices framework)
// for a bundle's registered actions. Exits 1 if there are none.
//
//   swiftc -o registration-check registration-check.swift
//   open MyApp.app && ./registration-check <bundle-id>
//
// Launch the app once first: for an app that was only lsregister'ed, linkd
// answered "bundle was not found on the device".
import Foundation
import ObjectiveC

dlopen("/System/Library/PrivateFrameworks/LinkServices.framework/LinkServices", RTLD_NOW)
let bundleID = CommandLine.arguments[1] as NSString
guard let providerType = objc_getClass("LNMetadataProvider") as? NSObject.Type else { fatalError("LinkServices unavailable") }
let provider = providerType.init()

typealias RegisterForce = @convention(c) (NSObject, Selector, NSString, Bool, @escaping @convention(block) (NSError?) -> Void) -> Void
let registerSel = NSSelectorFromString("registerBundleWithIdentifier:force:reply:")
let register = unsafeBitCast(provider.method(for: registerSel), to: RegisterForce.self)
let done = DispatchSemaphore(value: 0)
register(provider, registerSel, bundleID, true) { error in
    if let error { print("register error: \(error)") }
    done.signal()
}
done.wait()

typealias Query = @convention(c) (NSObject, Selector, NSString, AutoreleasingUnsafeMutablePointer<NSError?>) -> AnyObject?
func query(_ name: String) -> AnyObject? {
    let sel = NSSelectorFromString(name)
    var error: NSError?
    let result = unsafeBitCast(provider.method(for: sel), to: Query.self)(provider, sel, bundleID, &error)
    if let error { print("\(name) error: \(error.localizedDescription)") }
    return result
}
let actions = (query("actionIdentifiersForBundleIdentifier:error:") as? [String] ?? []).sorted()
print("actions: \(actions)")
print("shortcutsProvider: \(query("appShortcutsProviderMangledTypeNameForBundleIdentifier:error:") ?? "none" as NSString)")
exit(actions.isEmpty ? 1 : 0)
