import UIKit
import WebKit
import Photos
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

extension WebViewController {
    // MARK: - Preloaded Recent 3 Photos (PHPhotoLibrary)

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
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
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
                        targetSize: CGSize(width: 240, height: 240),
                        contentMode: .aspectFill,
                        options: reqOpts
                    ) { image, _ in
                        guard let image,
                              let dataUrl = Self.resizeAndEncodeJPEG(image, maxSide: 240, quality: 0.72) else {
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
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil)
            guard let asset = fetched.firstObject else {
                self.dispatchRecentPhotoLoaded(id: assetId, dataUrl: "")
                return
            }
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .highQualityFormat
            opts.resizeMode = .fast
            opts.isNetworkAccessAllowed = true
            opts.isSynchronous = true

            var encoded = ""
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 1280, height: 1280),
                contentMode: .aspectFit,
                options: opts
            ) { image, _ in
                if let image, let dataUrl = Self.resizeAndEncodeJPEG(image, maxSide: 1280, quality: 0.80) {
                    encoded = dataUrl
                }
            }
            self.dispatchRecentPhotoLoaded(id: assetId, dataUrl: encoded)
        }
    }

    nonisolated private func dispatchRecentPhotosPayload(_ payload: [String: Any]) {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let jsonStr = String(data: jsonData, encoding: .utf8) else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript("window.__onNativeRecentPhotos && window.__onNativeRecentPhotos(\(jsonStr));", completionHandler: nil)
        }
    }

    nonisolated private func dispatchRecentPhotoLoaded(id: String, dataUrl: String) {
        let payload: [String: String] = ["id": id, "dataUrl": dataUrl]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let jsonStr = String(data: jsonData, encoding: .utf8) else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript("window.__onNativeRecentPhotoLoaded && window.__onNativeRecentPhotoLoaded(\(jsonStr));", completionHandler: nil)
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
                guard let data = try? JSONSerialization.data(withJSONObject: args),
                      let json = String(data: data, encoding: .utf8) else { return }
                webView?.evaluateJavaScript("window.__onNativePhotosPicked?.(...\(json));")
                if encoded.count < providers.count {
                    webView?.evaluateJavaScript("window.__onNativePhotoError?.('部分照片未能读取，请重试');")
                }
                return
            }
            let provider = providers[index]
            let callback: (String?) -> Void = { [weak self] value in
                DispatchQueue.main.async {
                    guard self != nil else { return }
                    if let value { encoded.append(value) }
                    next(index + 1)
                }
            }
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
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
                if let result { callback(result); return }
                provider.loadObject(ofClass: UIImage.self) { object, _ in
                    callback((object as? UIImage).flatMap { Self.resizeAndEncodeJPEG($0) })
                }
            }
        }
        next(0)
    }
}
