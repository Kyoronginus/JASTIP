//
//  QRScannerViewModel.swift
//  JASTIP
//
//  Created by Tohru Djunaedi Sato on 11/10/26.
//

import SwiftUI
import AVFoundation
import CoreHaptics
import CoreMotion
import UIKit

@Observable
class QRScannerViewModel {
    let scanner = QRScannerManager()
    private let motionManager = CMMotionManager()
    private var isChoosingInitialCamera = false
    
    var scannedCode: String? = nil
    var detectedPiece: PieceModel? = nil
    var confirmedWeight: Int? = nil
    var hasConfirmedDetectedItem = false
    var closedStoreWarning: String? = nil
    
    var session: GameSessionViewModel
    var targetIsSuitcase: Bool
    var allowsEitherLuggage: Bool
    var onScanned: ((PieceModel?, String, Int?, Bool) -> Void)? = nil
    var audioPlayer: AVAudioPlayer?
    private var hapticEngine: CHHapticEngine?
    @ObservationIgnored private var warningClearTask: Task<Void, Never>? = nil
    
    var headerTitle: String {
        confirmedWeight != nil ? "PIECE CONFIRMED" : "QR DETECTED"
    }
    
    var isShowingPopup: Bool {
        scannedCode != nil
    }
    
    init(
        session: GameSessionViewModel,
        isSuitcase: Bool = true,
        allowsEitherLuggage: Bool = false,
        onScanned: ((PieceModel?, String, Int?, Bool) -> Void)? = nil
    ) {
        self.session = session
        self.targetIsSuitcase = isSuitcase
        self.allowsEitherLuggage = allowsEitherLuggage
        self.onScanned = onScanned
        setupAudioPlayer()
        setupHaptics()
    }

    func startScanning() {
        scanner.onCodeDetected = { [weak self] code in
            self?.handleDetectedCode(code)
        }

        chooseInitialCameraAndStartScanning()
    }

    private func chooseInitialCameraAndStartScanning() {
        guard motionManager.isDeviceMotionAvailable else {
            scanner.startScanning()
            return
        }

        isChoosingInitialCamera = true
        motionManager.deviceMotionUpdateInterval = 0.1
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, self.isChoosingInitialCamera else { return }

            self.isChoosingInitialCamera = false
            self.motionManager.stopDeviceMotionUpdates()

            guard let motion else {
                self.scanner.startScanning()
                return
            }

            // Hanya deteksi permukaan meja jika layar HP menghadap atas (gravity.z negatif).
            // Jika HP miring atau layar menghadap bawah, langsung pakai kamera belakang.
            let isScreenFacingUp = motion.gravity.z <= -0.92
            if isScreenFacingUp {
                self.scanner.startWithSurfaceDetectionIfScreenUp()
            } else {
                self.scanner.setCameraPosition(.back)
                self.scanner.startScanning()
            }
        }
    }
    
    func stopScanning() {
        warningClearTask?.cancel()
        closedStoreWarning = nil
        isChoosingInitialCamera = false
        motionManager.stopDeviceMotionUpdates()
        scanner.stopScanning()
    }
    
    func handleDetectedCode(_ code: String) {
        guard scannedCode == nil else { return }
        guard let piece = PieceCatalog.findPiece(by: code) else { return }

        if session.isPieceFromClosedStore(piece) {
            triggerClosedStoreRejection(for: piece)
            return
        }

        warningClearTask?.cancel()
        closedStoreWarning = nil
        playBeep()
        playScanHaptic()
        self.scannedCode = code
        self.detectedPiece = piece
        self.confirmedWeight = session.weight(for: code)
    }

    private func triggerClosedStoreRejection(for piece: PieceModel) {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        warningClearTask?.cancel()
        closedStoreWarning = "\(piece.color.categoryName) store is closed this day!"

        warningClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            self?.closedStoreWarning = nil
        }
    }
    
    func confirmWeight() {
        guard let code = scannedCode else { return }
        self.confirmedWeight = session.weight(for: code)
    }
    
    func resetScan() {
        self.scannedCode = nil
        self.detectedPiece = nil
        self.confirmedWeight = nil
        self.hasConfirmedDetectedItem = false
        scanner.startScanning()
    }

    func confirmDetectedItem() {
        guard detectedPiece != nil, confirmedWeight != nil else { return }
        hasConfirmedDetectedItem = true
    }
    
    func finishScan(isSuitcase: Bool) {
        guard let code = scannedCode else { return }
        onScanned?(detectedPiece, code, confirmedWeight, isSuitcase)
    }
    
    // Fungsi lama: tambahkan isSuitcase di onScanned
    func selectDestination(isSuitcase: Bool) {
        guard let code = scannedCode, let weight = confirmedWeight, let piece = detectedPiece else { return }
        session.recordItemPlacement(piece: piece, weight: weight, isSuitcase: isSuitcase)
        onScanned?(piece, code, weight, isSuitcase)
    }
    
    func confirmAndContinue(isSuitcase: Bool) {
        guard let code = scannedCode, let weight = confirmedWeight, let piece = detectedPiece else { return }
        onScanned?(piece, code, weight, isSuitcase)
    }
    
    func flipCamera() {
        scanner.flipCamera()
    }
    
    // preload audio ke buffer hardware)
    private func setupAudioPlayer() {
        AudioManager.configureAudioSession()
        guard let data = NSDataAsset(name: "cashier-beep")?.data else { return }
        audioPlayer = try? AVAudioPlayer(data: data)
        audioPlayer?.currentTime = 0.27 // Langsung arahkan ke titik suara mulai
        audioPlayer?.prepareToPlay()
    }

    private func setupHaptics() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }

        do {
            hapticEngine = try CHHapticEngine()
            try hapticEngine?.start()
        } catch {
            hapticEngine = nil
        }
    }

    private func playScanHaptic() {
        guard let hapticEngine else {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return
        }

        let intensity = CHHapticEventParameter(
            parameterID: .hapticIntensity,
            value: 0.8
        )
        let sharpness = CHHapticEventParameter(
            parameterID: .hapticSharpness,
            value: 0.5
        )
        let event = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [intensity, sharpness],
            relativeTime: 0,
            duration: 0.35
        )

        do {
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try hapticEngine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    func playBeep() {
        AudioManager.configureAudioSession()
        audioPlayer?.currentTime = 0.27 // Reset ke titik suara mulai, bukan ke bagian hening
        audioPlayer?.play()
    }
}
