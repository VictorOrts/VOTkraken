/// Keeps the last result of something slow, so that drawing a view again does not work it out once more.
/// Kept in a `@State`: it is not observed, and changing it while drawing draws nothing again.
@MainActor
final class Memo<Key: Equatable, Value> {
    private var last: (key: Key, value: Value)?

    func callAsFunction(_ key: Key, _ make: () -> Value) -> Value {
        if let last, last.key == key { return last.value }
        let value = make()
        last = (key, value)
        return value
    }
}
