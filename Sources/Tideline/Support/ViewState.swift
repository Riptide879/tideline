import SwiftUI

/// SwiftUI's `State` property wrapper, by a name that is only a type. Use
/// `@ViewState` wherever SwiftUI code would write `@State`.
///
/// From the macOS 27 SDK, `@State` is also a macro, and the compiler picks the
/// macro. Its plugin ships with Xcode but not with the Command Line Tools, so
/// with the Command Line Tools alone every `@State` fails to build ("plugin for
/// module 'SwiftUIMacros' not found"). This name reaches the property wrapper
/// directly, which builds with either and behaves as `@State` always has.
typealias ViewState<Value> = SwiftUI.State<Value>
