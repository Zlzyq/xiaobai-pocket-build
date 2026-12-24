import UIKit
import WebKit
import Photos
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

extension WebViewController {
    // MARK: - Preloaded Recent Photos (PHPhotoLibrary)

    func preloadRecentPhotos(limit: Int, promptIfNotDetermined: Bool) {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .authorized || status == .limited {
            fetchRecentPhotoThumbnails(limit: limit)
            return
        }
        if status == .notDetermined {
            if promptIfNotDetermined {
                PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] newStatus in
                    guard let self else { return }
                    if newStatus == .authorized || newStatus == .limited {
                        DispatchQueue.main.async { self.fetchRecentPhotoThumbnails(limit: limit) }
                    } else {
                        self.dispatchRecentPhotosPayload(["permission": "denied", "items": []])
                    }
                }
            } else {
                dispatchRecentPhotosPayload(["permission": "denied", "items": []])
            }
            return
        }
        if status == .restricted {
            dispatchRecentPhotosPayload(["permission": "denied", "items": []])
            return
        }
        if promptIfNotDetermined {
            DispatchQueue.main.async { [weak self] in
                guard let self, let presenter = self.topPresenter else { return }
                let alert = UIAlertController(
                    title: "需要相册权限",
                    message: "开启后才能快速预览最近照片，也可以直接点“相册”系统选择器添加。",
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                alert.addAction(UIAlertAction(title: "前往设置", style: .default) { _ in
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                })
                presenter.present(alert, animated: true)
            }
        }
        dispatchRecentPhotosPayload(["permission": "denied", "items": []])
    }

    private func fetchRecentPhotoThumbnails(limit: Int) {
        guard !loadingRecentThumbnails else { return }
        loadingRecentThumbnails = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            defer { DispatchQueue.main.async { self.loadingRecentThumbnails = false } }
            let opts = PHFetchOptions()
            opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            opts.fetchLimit = limit
            let result = PHAsset.fetchAssets(with: .image, options: opts)
            let count = min(limit, result.count)
            if count == 0 {
                self.dispatchRecentPhotosPayload(["permission": "granted", "items": []])
                return
            }

            let manager = PHImageManager.default()
            let reqOpts = PHImageRequestOptions()
            reqOpts.deliveryMode = .highQualityFormat
            reqOpts.resizeMode = .fast
            reqOpts.isNetworkAccessAllowed = false
            reqOpts.isSynchronous = true

            var items: [[String: String]] = []
            for idx in 0..<count {
                autoreleasepool {
                    let asset = result.object(at: idx)
                    manager.requestImage(
                        for: asset,
                        targetSize: CGSize(width: 200, height: 200),
                        contentMode: .aspectFill,
                        options: reqOpts
                    ) { image, _ in
                        guard let image,
                              let dataUrl = Self.resizeAndEncodeJPEG(image, maxSide: 200, quality: 0.68) else {
                            return
                        }
                        items.append([
                            "id": asset.localIdentifier,
                            "thumb": dataUrl
                        ])
                    }
                }
            }
            self.dispatchRecentPhotosPayload(["permission": "granted", "items": items])
        }
    }

    func loadFullRecentPhoto(assetId: String) {
        guard !recentRequests.contains(assetId) else { return }
        guard recentRequests.count < 4 else {
            dispatchRecentPhotoLoaded(id: assetId, dataUrl: "")
            return
        }
        recentRequests.insert(assetId)
        // A serial worker bounds both iCloud fetches and bitmap encoding.
        Self.recentWorker.async { [weak self] in
            guard let self else { return }
            var encoded = ""
            defer {
                let value = encoded
                DispatchQueue.main.async {
                    self.recentRequests.remove(assetId)
                    self.dispatchRecentPhotoLoaded(id: assetId, dataUrl: value)
                }
            }
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil)
            guard let asset = fetched.firstObject else { return }
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .highQualityFormat
            opts.resizeMode = .fast
            opts.isNetworkAccessAllowed = true
            opts.isSynchronous = true
            let deadline = Date().addingTimeInterval(25)
            opts.progressHandler = { _, _, stop, _ in
                if Date() > deadline { stop.pointee = true }
            }
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 1280, height: 1280),
                                                 contentMode: .aspectFit, options: opts) { image, _ in
                encoded = image.flatMap { Self.resizeAndEncodeJPEG($0) } ?? ""
            }
        }
    }

    nonisolated private static let recentWorker = DispatchQueue(label: "ripple.photos.full", qos: .userInitiated)

    nonisolated private func dispatchRecentPhotosPayload(_ payload: [String: Any]) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: []),
                  let jsonStr = String(data: jsonData, encoding: .utf8) else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self, let url = self.webView?.url, RippleOrigin.matches(url, self.resolvedServerURL()) else { return }
                self.webView?.evaluateJavaScript("window.__onNativeRecentPhotos && window.__onNativeRecentPhotos(\(jsonStr));", completionHandler: nil)
            }
        }
    }

    nonisolated private func dispatchRecentPhotoLoaded(id: String, dataUrl: String) {
        let payload: [String: String] = ["id": id, "dataUrl": dataUrl]
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: []),
                  let jsonStr = String(data: jsonData, encoding: .utf8) else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self, let url = self.webView?.url, RippleOrigin.matches(url, self.resolvedServerURL()) else { return }
                self.webView?.evaluateJavaScript("window.__onNativeRecentPhotoLoaded && window.__onNativeRecentPhotoLoaded(\(jsonStr));", completionHandler: nil)
            }
        }
    }

    func presentNativePhotoPicker(limit: Int) {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = limit
        config.preferredAssetRepresentationMode = .compatible
        config.selection = .ordered
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        if let presenter = topPresenter {
            presenter.present(picker, animated: true)
        } else {
            let request = pickerRequestID
            pickerRequestID = nil
            if let request, request.hasPrefix("local:") {
                launchEntry.photos([], owner: String(request.dropFirst(6)))
            } else if let url = webView?.url, RippleOrigin.matches(url, resolvedServerURL()) {
                if let args = try? JSONSerialization.data(withJSONObject: [[String](), request ?? ""]),
                   let json = String(data: args, encoding: .utf8) {
                    webView?.evaluateJavaScript("window.__onNativePhotosPicked?.(...\(json));", completionHandler: nil)
                }
                webView?.evaluateJavaScript("window.__onNativePhotoError?.('当前无法打开相册，请稍后重试');", completionHandler: nil)
            }
        }
    }

    nonisolated private static func resizeAndEncodeJPEG(_ image: UIImage, maxSide: CGFloat = 1280, quality: CGFloat = 0.80) -> String? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let longest = max(size.width, size.height)
        let scaleFactor = longest > maxSide ? (maxSide / longest) : 1.0
        let targetSize = CGSize(
            width: max(1, floor(size.width * scaleFactor)),
            height: max(1, floor(size.height * scaleFactor))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        guard let data = rendered.jpegData(compressionQuality: quality) else { return nil }
        return "data:image/jpeg;base64," + data.base64EncodedString()
    }
}


extension WebViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let request = pickerRequestID
        pickerRequestID = nil
        picker.dismiss(animated: true)
        let providers = results.map(\.itemProvider)
        var encoded = [String]()

        // File representations live only inside their callback. Resample there,
        // before decoding the next photo, and retain the user's selection order.
        func next(_ index: Int) {
            guard index < providers.count else {
                if let request, request.hasPrefix("local:") {
                    launchEntry.photos(encoded, owner: String(request.dropFirst(6)))
                    return
                }
                let args: [Any] = [encoded, request ?? ""]
                guard let url = webView?.url, RippleOrigin.matches(url, resolvedServerURL()),
                      let data = try? JSONSerialization.data(withJSONObject: args),
                      let json = String(data: data, encoding: .utf8) else { return }
                webView?.evaluateJavaScript("window.__onNativePhotosPicked?.(...\(json));")
                if encoded.count < providers.count {
                    webView?.evaluateJavaScript("window.__onNativePhotoError?.('部分照片未能读取，请重试');")
                }
                return
            }
            let provider = providers[index]
            // Both representations share one deadline. Only the main queue can
            // consume the continuation, so a late callback cannot advance twice.
            var progress: Progress?
            var pending: ((String?) -> Void)? = { value in
                if let value { encoded.append(value) }
                next(index + 1)
            }
            func finish(_ value: String?) {
                guard let resume = pending else { return }
                pending = nil
                progress = nil
                resume(value)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                progress?.cancel()
                finish(nil)
            }
            progress = provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak provider] url, _ in
                let result: String? = autoreleasepool {
                    let sourceOpts = [kCGImageSourceShouldCache: false] as CFDictionary
                    guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, sourceOpts) else { return nil }
                    let options: [CFString:Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 1280
                    ]
                    guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                          let data = UIImage(cgImage: thumb).jpegData(compressionQuality: 0.8) else { return nil }
                    return "data:image/jpeg;base64," + data.base64EncodedString()
                }
                DispatchQueue.main.async {
                    if let result { finish(result) }
                    else if let provider { loadData(provider) }
                    else { finish(nil) }
                }
            }
            func loadData(_ provider: NSItemProvider) {
                guard pending != nil else { return }
                progress = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    let encoded: String? = data.flatMap { raw in
                        autoreleasepool {
                            let sourceOpts = [kCGImageSourceShouldCache: false] as CFDictionary
                            guard let source = CGImageSourceCreateWithData(raw as CFData, sourceOpts) else { return nil }
                            let options: [CFString: Any] = [
                                kCGImageSourceCreateThumbnailFromImageAlways: true,
                                kCGImageSourceCreateThumbnailWithTransform: true,
                                kCGImageSourceThumbnailMaxPixelSize: 1280
                            ]
                            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                                  let jpeg = UIImage(cgImage: thumb).jpegData(compressionQuality: 0.8) else { return nil }
                            return "data:image/jpeg;base64," + jpeg.base64EncodedString()
                        }
                    }
                    DispatchQueue.main.async { finish(encoded) }
                }
            }
        }
        next(0)
    }
}
