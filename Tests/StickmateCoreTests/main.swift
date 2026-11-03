import Foundation
import Testing

// Runs every @Test in this folder. Usage: swift run StickmateTests [--filter Name]
let code: CInt = await Testing.__swiftPMEntryPoint(passing: nil)
exit(code)
