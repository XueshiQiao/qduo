/// Something in progress that can be stopped (a timer, a request, an AI stream).
public protocol Cancellable: AnyObject {
    func cancel()
}
