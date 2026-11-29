/// Where the wall's state comes from and where its actions go: the server through `WallClient`,
/// or a local mock. The bar's views take either.
@MainActor
public protocol WallSource: AnyObject {
    /// The newest state, or nil before the first one arrives.
    var state: WallState? { get }
    func send(_ action: WallState.Action)
}
