import SwiftUI

/// Drop-in replacement for `@State`.
///
/// Recent SDKs implement `@State` as a macro whose plugin ships only with Xcode,
/// so it fails to expand with the Command Line Tools toolchain. This wrapper stores
/// a plain `State` value inside a `DynamicProperty`, which SwiftUI manages the same way.
@propertyWrapper
struct ViewState<Value>: DynamicProperty {
    private let storage: State<Value>

    init(wrappedValue: Value) { storage = State(initialValue: wrappedValue) }

    var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }

    var projectedValue: Binding<Value> { storage.projectedValue }
}
