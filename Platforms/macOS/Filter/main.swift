import Foundation
import NetworkExtension

// Entry point of the Network Extension content filter system extension
// (packaged as a .systemextension bundle with an NEProviderClasses mapping in
// Info.plist). NSExtensionMain() is for app extensions and is not available
// on macOS; system extensions start with startSystemExtensionMode().
autoreleasepool {
    NEProvider.startSystemExtensionMode()
}
dispatchMain()
