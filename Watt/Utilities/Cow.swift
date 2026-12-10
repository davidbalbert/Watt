//
//  Cow.swift
//  Watt
//

// A copy-on-write box, like Rust's Arc. Copying a Cow shares its value. Mutating
// through `value` copies the value first if the box is shared (Arc::make_mut),
// so no other copy can see the write.
struct Cow<Value> {
    // Other code can hold a Box to identify or read a value. Only Cow can write to it.
    final class Box {
        fileprivate(set) var value: Value

        fileprivate init(_ value: Value) {
            self.value = value
        }
    }

    private(set) var box: Box

    init(_ value: Value) {
        box = Box(value)
    }

    init(sharing box: Box) {
        self.box = box
    }

    var value: Value {
        _read {
            yield box.value
        }
        _modify {
            if !isKnownUniquelyReferenced(&box) {
                box = Box(box.value)
            }
            yield &box.value
        }
    }

    mutating func isUnique() -> Bool {
        isKnownUniquelyReferenced(&box)
    }
}

// Box is a class, so Swift can't check this. It's safe because the only write to
// a Box is through value's _modify, which first makes sure no other Cow shares
// the Box. Code that holds a Box without a Cow (BTreeNode's indices) must not
// read it during a mutation, the same rule as for any value.
extension Cow: @unchecked Sendable where Value: Sendable {}
