import Foundation
import UniformTypeIdentifiers
import WebKit

final class EditorBridge: NSObject, WKScriptMessageHandler, WKURLSchemeHandler, WKNavigationDelegate {
    weak var owner: Editor?
    private static let imageQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "clio.markdown.images"
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()
    private var images = [ObjectIdentifier: BlockOperation]()
    deinit { for operation in images.values { operation.cancel() } }
    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
        owner?.receive(body)
    }
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let base = owner?.file?.folder.normalized, let url = task.request.url, url.host == "local" else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        let local = base.appendingPathComponent(String(url.path.dropFirst())).normalized
        guard local.path.hasPrefix(base.path + "/"),
            ["png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "tif", "tiff"].contains(local.ext),
            let type = UTType(filenameExtension: local.ext)?.preferredMIMEType
        else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let key = ObjectIdentifier(task)
        let read = BlockOperation()
        images[key] = read
        read.addExecutionBlock { [weak self, weak read] in
            guard read?.isCancelled == false else { return }
            let data = try? Data(contentsOf: local, options: .mappedIfSafe)
            DispatchQueue.main.async { [weak self, weak read] in
                guard let self, let read, self.images[key] === read else { return }
                defer { self.images.removeValue(forKey: key) }
                guard let data else {
                    task.didFailWithError(URLError(.fileDoesNotExist))
                    return
                }
                task.didReceive(
                    URLResponse(
                        url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: nil))
                guard !read.isCancelled else { return }
                task.didReceive(data)
                if !read.isCancelled { task.didFinish() }
            }
        }
        Self.imageQueue.addOperation(read)
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        images.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(
            action.request.url?.isFileURL == true && action.request.url?.path == owner?.html.path
                ? .allow : .cancel)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        NSLog("Clio WebKit content process terminated, restoring the editor")
        owner?.reload()
    }
}
