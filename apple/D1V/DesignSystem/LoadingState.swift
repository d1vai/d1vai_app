import Foundation

/// Lifecycle of a value loaded from the server.
public enum LoadingState<Value> {
    case idle
    case loading
    case loaded(Value)
    case failed(APIError)

    public var value: Value? {
        if case .loaded(let value) = self { return value }
        return nil
    }

    public var error: APIError? {
        if case .failed(let error) = self { return error }
        return nil
    }

    /// True before the first result arrives.
    public var isLoading: Bool {
        switch self {
        case .idle, .loading: return true
        default: return false
        }
    }
}

extension LoadingState: Equatable where Value: Equatable {}
extension LoadingState: Sendable where Value: Sendable {}
