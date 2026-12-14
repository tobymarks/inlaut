import AVFoundation
import Observation

@MainActor @Observable
final class PermissionController {
    private(set) var accessibilityGranted = TextInserter.isTrusted
    private(set) var microphoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized

    func refresh() {
        accessibilityGranted = TextInserter.isTrusted
        microphoneGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    func requestAccessibility() {
        TextInserter.requestTrust()
    }

    func requestMicrophone() {
        Task {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            refresh()
        }
    }

}
