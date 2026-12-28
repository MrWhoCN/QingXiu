import ImageCaptureCore
import Foundation

/// USB 联机拍摄：相机拍下的新文件自动下载到监看文件夹。
@MainActor final class Tether: NSObject, @preconcurrency ICDeviceBrowserDelegate, @preconcurrency ICCameraDeviceDelegate {
    unowned let m: AppModel; let browser = ICDeviceBrowser(); var camera: ICCameraDevice?, dir: URL?, ready = false
    init(_ m: AppModel) { self.m = m }
    func start(_ d: URL) { dir = d; browser.delegate = self; browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!; browser.start(); m.say("正在查找通过 USB 连接的相机…") }
    func stop() { camera?.requestCloseSession(); camera = nil; browser.stop(); ready = false }
    func deviceBrowser(_ b: ICDeviceBrowser, didAdd d: ICDevice, moreComing: Bool) { guard camera == nil, let c = d as? ICCameraDevice else { return }; camera = c; c.delegate = self; c.requestOpenSession() }
    func deviceBrowser(_ b: ICDeviceBrowser, didRemove d: ICDevice, moreGoing: Bool) { if d === camera { camera = nil; ready = false; m.say("相机已断开") } }
    func device(_ d: ICDevice, didOpenSessionWithError e: Error?) { if let e { m.say("无法连接相机：\(e.localizedDescription)") } else { m.say("已连接 \(d.name ?? "相机")，拍摄后会自动传入") } }
    func deviceDidBecomeReady(withCompleteContentCatalog d: ICCameraDevice) { ready = true }
    func cameraDevice(_ c: ICCameraDevice, didAdd items: [ICCameraItem]) { guard ready, let dir else { return }
        for case let f as ICCameraFile in items { f.requestDownload(options: [.downloadsDirectoryURL: dir, .overwrite: false]) { _, e in if let e { Task { @MainActor in self.m.say("传输失败：\(e.localizedDescription)") } } } } }
    func device(_ d: ICDevice, didCloseSessionWithError e: Error?) {}
    func didRemove(_ d: ICDevice) { camera = nil; ready = false }
    func cameraDevice(_ c: ICCameraDevice, didRemove i: [ICCameraItem]) {}
    func cameraDevice(_ c: ICCameraDevice, didReceiveThumbnail t: CGImage?, for i: ICCameraItem, error: Error?) {}
    func cameraDevice(_ c: ICCameraDevice, didReceiveMetadata m: [AnyHashable: Any]?, for i: ICCameraItem, error: Error?) {}
    func cameraDevice(_ c: ICCameraDevice, didRenameItems i: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ c: ICCameraDevice) {}
    func cameraDevice(_ c: ICCameraDevice, didReceivePTPEvent d: Data) {}
    func cameraDeviceDidRemoveAccessRestriction(_ d: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ d: ICDevice) {}
}
