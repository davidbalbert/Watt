//
//  BTreeNode.swift
//  Watt
//

// A node's contents live in a Cow. Every write goes through editLeaf or
// editChildren, which copy shared contents first. Nothing outside this file
// can write to a node any other way.
//
// So a child with refcount 1 under a unique parent is unique: only the parent's
// editChildren gives mutable access to a child, it makes the parent unique
// first, and copying a shared parent retains its children.
struct BTreeNode<Summary> where Summary: BTreeSummary {
    typealias Leaf = Summary.Leaf

    static var minChild: Int { 4 }
    static var maxChild: Int { 8 }

    struct Contents {
        var height: Int
        var count: Int // in base units
        var leafCount: Int

        // children and leaf are mutually exclusive
        var children: [BTreeNode]
        var leaf: Leaf
        var summary: Summary

        var mutationCount: Int = 0

#if DEBUG
        var copyCount: Int = 0
#endif
    }

    // A read-only handle to a node's contents. Indices use handles to identify and
    // read nodes without retaining the tree.
    typealias Storage = Cow<Contents>.Box

    private var contents: Cow<Contents>

    var storage: Storage {
        contents.box
    }

    init(storage: Storage) {
        contents = Cow(sharing: storage)
    }

    init() {
        self.init(leaf: .zero)
    }

    init(leaf: Leaf) {
        contents = Cow(Contents(height: 0, count: leaf.count, leafCount: 1, children: [], leaf: leaf, summary: Summary(summarizing: leaf)))
    }

    init<S>(children: S) where S: Sequence<BTreeNode> {
        contents = Cow(Contents(height: 0, count: 0, leafCount: 0, children: Array(children), leaf: .zero, summary: .zero))
        updateNonLeafMetadata()
    }

    var height: Int {
        contents.value.height
    }

    var isLeaf: Bool {
        height == 0
    }

    var count: Int {
        contents.value.count
    }

    var leafCount: Int {
        contents.value.leafCount
    }

    var isEmpty: Bool {
        count == 0
    }

    // A getter, not _read. Contents is address-only (Chunk contains a resilient stdlib
    // type), so borrowing from a node the statement replaces, as in
    // `node = node.children[0]`, copies all of Contents. Returning the array costs one retain.
    var children: [BTreeNode] {
        guard !isLeaf else { fatalError("children called on a leaf node") }
        return contents.value.children
    }

    var leaf: Leaf {
        _read {
            guard isLeaf else { fatalError("leaf called on a non-leaf node") }
            yield contents.value.leaf
        }
    }

    var summary: Summary {
        contents.value.summary
    }

    var mutationCount: Int {
        contents.value.mutationCount
    }

#if DEBUG
    // How many times these contents, or the contents they came from, were copied
    // because they were shared.
    var copyCount: Int {
        contents.value.copyCount
    }
#endif

    var isUndersized: Bool {
        if isLeaf {
            return leaf.isUndersized
        } else {
            return children.count < BTreeNode.minChild
        }
    }

    mutating func isUnique() -> Bool {
        contents.isUnique()
    }

    @discardableResult
    mutating func editLeaf<R>(_ body: (inout Leaf) -> R) -> R {
        precondition(isLeaf, "editLeaf called on a non-leaf node")
        willEdit()
        defer {
            contents.value.count = contents.value.leaf.count
            contents.value.summary = Summary(summarizing: contents.value.leaf)
        }
        return body(&contents.value.leaf)
    }

    // When body returns, children must have 1...maxChild nodes of the same
    // height, none of them undersized.
    @discardableResult
    mutating func editChildren<R>(_ body: (inout [BTreeNode]) -> R) -> R {
        precondition(!isLeaf, "editChildren called on a leaf node")
        willEdit()
        defer { updateNonLeafMetadata() }
        return body(&contents.value.children)
    }

    // Removes the children, leaving an empty leaf. If nothing else can see this
    // node, the array moves out and each child keeps its refcount. Otherwise the
    // array is shared, so every child is too.
    mutating func takeChildren() -> [BTreeNode] {
        precondition(!isLeaf, "takeChildren called on a leaf node")
        var children: [BTreeNode] = []
        if contents.isUnique() {
            swap(&children, &contents.value.children)
        } else {
            children = contents.value.children
        }
        self = BTreeNode()
        return children
    }

    private mutating func willEdit() {
#if DEBUG
        if !contents.isUnique() {
            contents.value.copyCount += 1
        }
#endif
        // Indices into this node are now invalid.
        contents.value.mutationCount &+= 1
    }

    private mutating func updateNonLeafMetadata() {
        let children = contents.value.children
        assert(1 <= children.count && children.count <= BTreeNode.maxChild)

        let height = children[0].height + 1
        var count = 0
        var leafCount = 0
        var summary = Summary.zero

        for child in children {
            assert(child.height + 1 == height)
            assert(!child.isUndersized)
            count += child.count
            leafCount += child.leafCount
            summary += child.summary
        }

        contents.value.height = height
        contents.value.count = count
        contents.value.leafCount = leafCount
        contents.value.summary = summary
    }
}

// Checked by the compiler: a node is Sendable when its leaves and summaries are,
// because then Cow<Contents> is.
extension BTreeNode: Sendable where Summary: Sendable, Summary.Leaf: Sendable {}
extension BTreeNode.Contents: Sendable where Summary: Sendable, Summary.Leaf: Sendable {}

extension BTreeNode: Equatable {
    static func == (lhs: BTreeNode, rhs: BTreeNode) -> Bool {
        lhs.storage === rhs.storage
    }
}
