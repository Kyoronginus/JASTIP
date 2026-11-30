//
//  QRScannerManager.swift
//  JASTIP
//
//  Created by Tohru Djunaedi Sato on 10/10/26.
//

import AVFoundation
import Vision

@Observable
class QRScannerManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var scannedCode: String?
    var onCodeDetected: ((String) -> Void)?
    
    let session = AVCaptureSession()
    
    @ObservationIgnored private let sessionQueue = DispatchQueue(label: "camera.session.queue", qos: .userInitiated)
    @ObservationIgnored private let videoProcessingQueue = DispatchQueue(label: "camera.frame.processing", qos: .userInitiated)
    @ObservationIgnored private let videoOutput = AVCaptureVideoDataOutput()
    @ObservationIgnored private var isProcessing = false
    @ObservationIgnored private var lastScanTime = Date.distantPast
    
    @ObservationIgnored private var currentInput: AVCaptureDeviceInput?
    @ObservationIgnored private var frontInput: AVCaptureDeviceInput?
    @ObservationIgnored private var backInput: AVCaptureDeviceInput?
    @ObservationIgnored private var isProbingBackCameraSurface = false
    @ObservationIgnored private var probeFrameCount = 0
    var currentPosition: AVCaptureDevice.Position = .front
    private(set) var isSwitchingCamera = false

    
    override init() {
        super.init()
        sessionQueue.async { [weak self] in
            self?.setupCamera()
        }
    }
    
    private func setupCamera() {
        session.beginConfiguration()
        session.automaticallyConfiguresApplicationAudioSession = false
        if session.canSetSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        } else if session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        }
        
        if let initialInput = cachedInput(for: .front), session.canAddInput(initialInput) {
            self.currentInput = initialInput
            session.addInput(initialInput)
            configureFocus(for: initialInput.device)
        }
        
        // Pre-warm opposite camera input off the main thread for faster flips.
        _ = cachedInput(for: .back)
        
        if session.canAddOutput(videoOutput) {
            videoOutput.setSampleBufferDelegate(self, queue: videoProcessingQueue)
            videoOutput.alwaysDiscardsLateVideoFrames = true
            session.addOutput(videoOutput)
        }
        
        if let connection = videoOutput.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            // Keep Vision buffer un-mirrored; preview layer handles selfie mirroring separately.
            connection.isVideoMirrored = false
        }
        
        session.commitConfiguration()
    }
    
    private func cachedInput(for position: AVCaptureDevice.Position) -> AVCaptureDeviceInput? {
        switch position {
        case .front:
            if let frontInput { return frontInput }
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                return nil
            }
            frontInput = input
            return input
        case .back:
            if let backInput { return backInput }
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                return nil
            }
            backInput = input
            return input
        default:
            return nil
        }
    }
    
    func flipCamera() {
        guard !isSwitchingCamera else { return }
        videoProcessingQueue.async { [weak self] in
            self?.isProbingBackCameraSurface = false
        }
        let newPosition: AVCaptureDevice.Position = (currentPosition == .front) ? .back : .front
        setCameraPosition(newPosition)
    }

    /// Memakai kamera belakang sejenak untuk mendeteksi apakah punggung HP tertutup permukaan meja.
    /// Jika visual kamera belakang gelap/minim detail, otomatis pindah ke kamera depan.
    func startWithSurfaceDetectionIfScreenUp() {
        setCameraPosition(.back)
        videoProcessingQueue.async { [weak self] in
            self?.probeFrameCount = 0
            self?.isProbingBackCameraSurface = true
        }
        startScanning()
    }

    func setCameraPosition(_ position: AVCaptureDevice.Position) {
        guard position != currentPosition, !isSwitchingCamera else { return }
        isSwitchingCamera = true

        sessionQueue.async { [weak self] in
            guard let self else { return }
            defer {
                DispatchQueue.main.async {
                    self.isSwitchingCamera = false
                }
            }

            guard let newInput = self.cachedInput(for: position) else { return }

            self.session.beginConfiguration()
            let previousInput = self.currentInput
            if let previousInput {
                self.session.removeInput(previousInput)
            }

            guard self.session.canAddInput(newInput) else {
                if let previousInput, self.session.canAddInput(previousInput) {
                    self.session.addInput(previousInput)
                }
                self.session.commitConfiguration()
                return
            }

            self.session.addInput(newInput)
            self.currentInput = newInput
            self.configureFocus(for: newInput.device)

            if let connection = self.videoOutput.connection(with: .video), connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                // Keep Vision buffer un-mirrored on both cameras so QR decoding works reliably.
                connection.isVideoMirrored = false
            }

            self.session.commitConfiguration()

            DispatchQueue.main.async {
                self.currentPosition = position
            }
        }
    }

    private func configureFocus(for device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isAutoFocusRangeRestrictionSupported {
                device.autoFocusRangeRestriction = .near
            }
        } catch {
            // Device focus configuration is optional; scanning still proceeds with defaults.
        }
    }
    
    func startScanning() {
        sessionQueue.async { [weak self] in
            guard let self, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }
    
    func stopScanning() {
        videoProcessingQueue.async { [weak self] in
            self?.isProbingBackCameraSurface = false
            self?.probeFrameCount = 0
        }
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }
    
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        if isProbingBackCameraSurface {
            handleBackCameraSurfaceProbe(pixelBuffer: pixelBuffer)
            return
        }

        // debounce 1 sec
        guard Date().timeIntervalSince(lastScanTime) > 1.0 else { return }
        guard !isProcessing else { return }
        
        isProcessing = true
        
        let request = VNDetectBarcodesRequest { [weak self] req, _ in
            defer { self?.isProcessing = false }
            
            guard let results = req.results as? [VNBarcodeObservation] else { return }
            
            for barcode in results {
                guard let payload = barcode.payloadStringValue,
                      payload.hasPrefix("JASTIP") else { continue }
                
                self?.lastScanTime = Date()
                DispatchQueue.main.async {
                    self?.scannedCode = payload
                    self?.onCodeDetected?(payload)
                }
                break
            }
        }
        
        request.symbologies = [.microQR, .qr, .code39]
        
//        request.regionOfInterest = CGRect(x: 0.375, y: 0.25, width: 0.25, height: 0.5)'
        
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        try? handler.perform([request])
    }

    private func handleBackCameraSurfaceProbe(pixelBuffer: CVPixelBuffer) {
        probeFrameCount += 1
        // Tunggu ~6 frame (~200ms) agar auto-exposure kamera belakang stabil dulu
        guard probeFrameCount >= 6 else { return }
        isProbingBackCameraSurface = false

        let metrics = measureLumaAndEdgeComplexity(in: pixelBuffer)
        let isRestingOnTable = (metrics.meanLuma < 0.22 && metrics.meanEdgeContrast < 0.035)
            || (metrics.meanLuma < 0.45 && metrics.meanEdgeContrast < 0.015)

        print(
            String(
                format: "QRScanner probe -> meanLuma: %.3f, edgeContrast: %.4f, switchToFront: %@",
                metrics.meanLuma,
                metrics.meanEdgeContrast,
                isRestingOnTable ? "true" : "false"
            )
        )

        if isRestingOnTable {
            setCameraPosition(.front)
        }
    }

    private func measureLumaAndEdgeComplexity(in pixelBuffer: CVPixelBuffer) -> (meanLuma: Double, meanEdgeContrast: Double) {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width: Int
        let height: Int
        let bytesPerRow: Int
        let pixelStride: Int
        let basePointer: UnsafeMutablePointer<UInt8>?

        if CVPixelBufferIsPlanar(pixelBuffer) {
            width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            pixelStride = 1
            basePointer = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)?.assumingMemoryBound(to: UInt8.self)
        } else {
            width = CVPixelBufferGetWidth(pixelBuffer)
            height = CVPixelBufferGetHeight(pixelBuffer)
            bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            pixelStride = 4
            basePointer = CVPixelBufferGetBaseAddress(pixelBuffer)?.assumingMemoryBound(to: UInt8.self)
        }

        guard let base = basePointer, width > 32, height > 32 else {
            return (meanLuma: 1.0, meanEdgeContrast: 1.0)
        }

        let sampleStep = 16
        var lumaSum = 0
        var edgeSum = 0
        var sampleCount = 0

        var y = 0
        while y < height - sampleStep {
            let rowPtr = base.advanced(by: y * bytesPerRow)
            let nextRowPtr = base.advanced(by: (y + sampleStep) * bytesPerRow)

            var x = 0
            while x < width - sampleStep {
                let offset = x * pixelStride
                let center = Int(rowPtr[offset])
                let right = Int(rowPtr[(x + sampleStep) * pixelStride])
                let bottom = Int(nextRowPtr[offset])

                lumaSum += center
                edgeSum += abs(center - right) + abs(center - bottom)
                sampleCount += 1

                x += sampleStep
            }
            y += sampleStep
        }

        guard sampleCount > 0 else {
            return (meanLuma: 1.0, meanEdgeContrast: 1.0)
        }

        let meanLuma = Double(lumaSum) / (Double(sampleCount) * 255.0)
        let meanEdgeContrast = Double(edgeSum) / (Double(sampleCount) * 2.0 * 255.0)
        return (meanLuma, meanEdgeContrast)
    }
}
