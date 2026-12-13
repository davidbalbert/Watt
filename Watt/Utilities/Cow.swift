//
//  Cow.swift
//  Watt
//

// Copies share a box. A write to `value` copies the box first if it is shared.
struct Cow<Value> {
    // Other code can hold a Box to identify or read a value. Only Cow can write to it.
    final class Box {
        // Identifies this allocation without keeping its value alive. Unlike an
        // ObjectIdentifier alone, a retained identity cannot suffer address reuse.
        final class Identity: Sendable {}
        let identity = Identity()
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
