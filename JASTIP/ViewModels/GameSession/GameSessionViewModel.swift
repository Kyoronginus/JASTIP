//
//  GameSessionViewModel.swift
//  JASTIP
//
//  Created by Feivel Qutby on 10/10/26.
//

import SwiftUI
import Observation

// Model pencatat riwayat per sesi draft yang berhasil
struct DraftRoundHistory: Identifiable {
    let id = UUID().uuidString
    let acceptedOrders: [JastipOrderModel]
    let confirmationMessage: String
}

struct StagedItem: Identifiable, Equatable {
    let id: UUID
    let piece: PieceModel
    let weight: Int
    var rotation: LuggageRotation = .deg0
    let lockedLuggage: LuggageType?
    let isAlreadyCountedInWeight: Bool
    var weightLuggage: LuggageType? = nil
}

enum RoundAnimationPhase: Equatable {
    case none
    case calendarTear(oldDay: Int, newDay: Int)
    case restock
}

@Observable
class GameSessionViewModel {
    // MARK: - Game Flow & Clock
    var currentHour: Int = 8
    var delayHours: Int = 0
    var isGameOver: Bool = false
    var isGameStarted: Bool = false
    var isSoloExhibition: Bool = false
    var hasProceededToGame: Bool = false
    var hasSeenStoryboard: Bool = false
    var sharedJastipOrders: [JastipOrderModel] = JastipOrderCatalog.getRandomSharedOrders(count: 3)
    var personalJastipOrders: [JastipOrderModel] = []   // hasil drafting, lokal per device
    var personalDraftHistory: [DraftRoundHistory] = []

    var candidateOrders: [JastipOrderModel] = []
    var visibleCandidateOrders: [JastipOrderModel] = []
    var selectedOrderIds: Set<String> = []
    
    // MARK: - Turn & Round System
    var turnOrder: [TurnPlayer] = []
    var currentTurnIndex: Int = 0
    var daysToGo: Int = 7
    var actionsUsedThisTurn: Int = 0
    var roundAnimationPhase: RoundAnimationPhase = .none
    
    func triggerRoundTransitionAnimation(from oldDay: Int, to newDay: Int) {
        let clampedOld = max(1, min(10, oldDay))
        let clampedNew = max(0, min(10, newDay))
        roundAnimationPhase = .calendarTear(oldDay: clampedOld, newDay: clampedNew)
    }
    
    func advanceToRestockAnimation() {
        roundAnimationPhase = .restock
    }
    
    func dismissRoundAnimation() {
        roundAnimationPhase = .none
    }
    
    /// Pemain yang saat ini sedang aktif mengambil giliran
    var currentTurnPlayer: TurnPlayer? {
        guard !turnOrder.isEmpty, currentTurnIndex >= 0, currentTurnIndex < turnOrder.count else {
            return nil
        }
        return turnOrder[currentTurnIndex]
    }
    
    /// Nama pemain aktif untuk ditampilkan di header ("maxwell's turn")
    var currentTurnPlayerName: String {
        currentTurnPlayer?.name ?? playerName
    }
    
    /// Mengecek apakah giliran sekarang adalah giliran HP ini
    var isMyTurn: Bool {
        if isSoloExhibition { return true }
        guard let currentTurnPlayer else { return true }
        guard let myID = lobbyService.currentPlayerID else { return true }
        return currentTurnPlayer.id == myID
    }
    
    // MARK: - Timer Boarding Hour
    var currentTimeString: String {
        String(format: "%02d:00", currentHour)
    }
    
    // MARK: - Airline & Flight
    var airlineCard: AirlineCardModel
    
    var boardingHour: Int {
        let clean = airlineCard.departureTime.replacingOccurrences(of: ".", with: ":")
        let hourStr = clean.split(separator: ":").first ?? "15"
        return (Int(hourStr) ?? 15) + delayHours
    }
    
    var displayedAirlineCard: AirlineCardModel {
        guard delayHours > 0 else { return airlineCard }
        return AirlineCardModel(
            id: airlineCard.id,
            airlineName: airlineCard.airlineName,
            maxCapacityKg: airlineCard.maxCapacityKg,
            maxCarryOnKg: airlineCard.maxCarryOnKg,
            departureTime: String(format: "%02d:00", boardingHour)
        )
    }
    
    // MARK: - Luggage & Items
    var suitWeight: Int = 0
    var carryWeight: Int = 0
    var pieceWeights: [String: Int] = [:]
    private var placedPieceWeightContributions: [UUID: Int] = [:]
    var revealedPieces: [RevealedPiece] = []
    
    // MARK: - Luggage Grids (3x5 Suitcase & 2x2 Carry-On)
    var suitcaseGrid: LuggageGridModel = .suitcase
    var carryOnGrid: LuggageGridModel = .carryOn
    var stagedItems: [StagedItem] = []
    var stagingWeight: Int? = nil
    
    // Snapshot untuk memulihkan posisi & berat koper jika user membatalkan penataan
    private var snapshotSuitcaseGrid: LuggageGridModel? = nil
    private var snapshotCarryOnGrid: LuggageGridModel? = nil
    private var snapshotSuitWeight: Int? = nil
    private var snapshotCarryWeight: Int? = nil
    
    var stagingPiece: PieceModel? {
        get { stagedItems.first?.piece }
        set {
            if let newPiece = newValue {
                stagedItems = [
                    StagedItem(
                        id: UUID(),
                        piece: newPiece,
                        weight: stagingWeight ?? (isZeroWeightHour ? 0 : weight(for: newPiece.id)),
                        rotation: .deg0,
                        lockedLuggage: nil,
                        isAlreadyCountedInWeight: false
                    )
                ]
            } else {
                stagedItems.removeAll()
            }
        }
    }
    
    // MARK: - Player & Leaderboard
    var playerName: String = UIDevice.current.name
    var isBoarded: Bool = false
    var isScoreSubmitted: Bool = false
    var droppedBlockKg: Int {
        guard isGameOver else { return 0 }
        return stagedItems.reduce(0) { total, item in
            total + item.weight
        }
    }
    var remotePlayers: [String: PlayerSyncPayload] = [:]
    var finalStandingsSnapshot: [PlayerStandingModel]? = nil
    
    // MARK: - Random Events State
    var currentEvent: RandomEventModel? = nil
    var activeHourEvent: RandomEventModel? = nil
    var triggeredUniqueEvents: Set<RandomEventType> = []
    var lastRoundEventType: RandomEventType?
    var consecutiveEventMisses: Int = 0
    
    // MARK: - Firebase Lobby
    var lobbyService = FirebaseLobbyService()
    
    var isDraftingObjective: Bool = false

    var canEndTurn: Bool {
        isMyTurn && !isDraftingObjective
    }
    
    // MARK: - Turn Action
    
    var maxTurnActionQuota: Int {
        switch activeHourEvent?.type {
        case .energyBoost:
            return 3
        case .customsIssue, .evacuation:
            return 1
        default:
            return 2
        }
    }
    
    var remainingTurnActionQuota: Int {
        maxTurnActionQuota - actionsUsedThisTurn
    }
    
    var canUseTurnAction: Bool {
        isMyTurn && remainingTurnActionQuota > 0 && currentEvent == nil && !isBoarded && !isGameOver
    }
    
    
    func consumeTurnActionQuota() {
        actionsUsedThisTurn += 1
    }

    
    // MARK: - Initialization
    init(airlineCard: AirlineCardModel = AirlineCardCatalog.getRandomCard()) {
        self.airlineCard = airlineCard
        generateRandomizedWeights()
        lobbyService.onGameStarted = { [weak self] card, weights in
            guard let self else { return }
            UserDefaults.standard.set(false, forKey: "hasSeenJastipOrdersHint")
            self.airlineCard = card
            self.pieceWeights = weights
            self.isGameStarted = true
            self.hasProceededToGame = false
            self.broadcastMyStatus()
        }
        lobbyService.onGameStateChanged = { [weak self] state in
            self?.applyCloudGameState(state)
        }
        lobbyService.onPlayerStatusesChanged = { [weak self] statuses in
            guard let self else { return }
            self.remotePlayers = statuses.filter { $0.key != self.lobbyService.currentPlayerID }
            self.captureFinalStandingsIfReady()
            self.checkAllPlayersBoarded()
        }
        lobbyService.onToastReceived = { [weak self] toast in
            guard let self = self else { return }
            // Cegah re-trigger animasi jika ID toast-nya sama
            if self.activeToast?.id != toast.id {
                self.activeToast = toast
            }
        }
        lobbyService.onScannedPiecesChanged = { [weak self] scans in
            guard let self else { return }
            self.revealedPieces = scans
            for scan in scans {
                self.pieceWeights[scan.piece.id] = scan.weight
            }
        }
    }
    
    // MARK: - Global Toast System
    var activeToast: ToastOptions? = nil
    
    func showToast(
        _ message: String,
        type: ToastModel = .info,
        duration: TimeInterval = 2.5,
        broadcast: Bool = true,
        displayLocally: Bool = true,
        playNotificationSound: Bool = false
    ) {
        let toast = ToastOptions(
            id: UUID().uuidString,
            message: message,
            type: type,
            duration: duration,
            playsNotificationSound: playNotificationSound ? true : nil,
            senderID: broadcast ? lobbyService.currentPlayerID : nil
        )
        if displayLocally {
            self.activeToast = toast
        }
        
        // Kirim ke semua device lain via Firebase
        if broadcast {
            Task {
                await lobbyService.publishToast(toast)
            }
        }
    }
    
    // MARK: - Game Lifecycle
    func startNewGame() {
        revealedPieces.removeAll()
        remotePlayers.removeAll()
        finalStandingsSnapshot = nil
        currentHour = 8
        delayHours = 0
        currentEvent = nil
        activeHourEvent = nil
        isGameOver = false
        isBoarded = false
        isScoreSubmitted = false
        isSoloExhibition = false
        hasProceededToGame = false
        hasSeenStoryboard = false
        triggeredUniqueEvents.removeAll()
        lastRoundEventType = nil
        consecutiveEventMisses = 0
        suitWeight = 0
        carryWeight = 0
        placedPieceWeightContributions.removeAll()
        actionsUsedThisTurn = 0
        suitcaseGrid = .suitcase
        carryOnGrid = .carryOn
        stagedItems.removeAll()
        stagingWeight = nil
        snapshotSuitcaseGrid = nil
        snapshotCarryOnGrid = nil
        self.candidateOrders.removeAll()
        self.visibleCandidateOrders.removeAll()
        self.selectedOrderIds.removeAll()
        generateRandomizedWeights()
        self.airlineCard = AirlineCardCatalog.getRandomCard()
        self.sharedJastipOrders = JastipOrderCatalog.getRandomSharedOrders(count: 3)
        self.personalJastipOrders.removeAll()
        self.personalDraftHistory.removeAll()
        self.isDraftingObjective = false
        self.turnOrder.removeAll()
        self.currentTurnIndex = 0
        self.daysToGo = 7
        self.roundAnimationPhase = .none
    }

    func startExhibitionScenario(_ scenario: ExhibitionScenario) {
        lobbyService.errorMessage = nil
        startNewGame()
        isGameStarted = false
        guard configureExhibitionScenario(scenario) else { return }
        guard let orderSet = scenario.makeOrderSet(startingWith: allLuggagePieces) else {
            lobbyService.errorMessage = "Could not create a playable exhibition order lineup."
            return
        }

        airlineCard = scenario.airlineCard
        sharedJastipOrders = orderSet.sharedOrders
        personalJastipOrders.removeAll()
        currentHour = scenario.startingHour
        daysToGo = scenario.daysToGo
        for (pieceID, weight) in scenario.additionalWeightOverrides {
            pieceWeights[pieceID] = weight
        }

        turnOrder = [TurnPlayer(id: "solo-exhibition", name: currentPlayerStatus.name)]
        currentTurnIndex = 0
        isSoloExhibition = true
        isGameStarted = true
        hasProceededToGame = true
        hasSeenStoryboard = true
    }

    private func configureExhibitionScenario(_ scenario: ExhibitionScenario) -> Bool {
        let resolvedPieces = scenario.startingPieces.compactMap { seed -> (ExhibitionPieceSeed, PieceModel)? in
            guard let piece = PieceCatalog.findPiece(by: seed.pieceID) else { return nil }
            return (seed, piece)
        }
        guard resolvedPieces.count == scenario.startingPieces.count else {
            lobbyService.errorMessage = "An exhibition scenario contains an unknown game piece."
            return false
        }

        var nextSuitcaseGrid = LuggageGridModel.suitcase
        var nextCarryOnGrid = LuggageGridModel.carryOn
        var nextSuitWeight = 0
        var nextCarryWeight = 0
        var nextRevealedPieces: [RevealedPiece] = []

        for (seed, piece) in resolvedPieces {
            let currentGrid = seed.luggage == .suitcase ? nextSuitcaseGrid : nextCarryOnGrid
            guard LuggagePlacementEngine.canPlace(
                piece: piece,
                at: seed.origin,
                rotation: seed.rotation,
                in: currentGrid
            ) else {
                lobbyService.errorMessage = "An exhibition scenario contains an invalid luggage layout."
                return false
            }

            let placedPiece = PlacedPiece(
                id: UUID(),
                piece: piece,
                origin: seed.origin,
                rotation: seed.rotation,
                assignedLuggage: seed.luggage
            )
            if seed.luggage == .suitcase {
                nextSuitcaseGrid.placedPieces.append(placedPiece)
                nextSuitWeight += seed.weight
            } else {
                nextCarryOnGrid.placedPieces.append(placedPiece)
                nextCarryWeight += seed.weight
            }
            nextRevealedPieces.append(
                RevealedPiece(piece: piece, weight: seed.weight, scannedBy: currentPlayerStatus.name)
            )
        }

        suitcaseGrid = nextSuitcaseGrid
        carryOnGrid = nextCarryOnGrid
        suitWeight = nextSuitWeight
        carryWeight = nextCarryWeight
        revealedPieces = nextRevealedPieces
        for seed in scenario.startingPieces {
            pieceWeights[seed.pieceID] = seed.weight
        }
        actionsUsedThisTurn = 0
        return true
    }
    
    func weight(for pieceId: String) -> Int {
        // 1. Cek apakah piece ini (atau kembarannya) sudah pernah direveal di carousel
        if let revealed = revealedPieces.first(where: { $0.id == pieceId }) {
            return revealed.weight
        }
        
        // 2. Cek apakah ada bobot terdaftar di dictionary pieceWeights
        if let weight = pieceWeights[pieceId] {
            return weight
        }
        
        // 3. Fallback konsistensi: jika ada piece dengan bentuk dan warna sama
        if let piece = PieceCatalog.findPiece(by: pieceId) {
            if let matchingRevealed = revealedPieces.first(where: { $0.piece.color == piece.color && $0.piece.shape == piece.shape }) {
                return matchingRevealed.weight
            }
            if let matchingId = pieceWeights.keys.first(where: { id in
                if let other = PieceCatalog.findPiece(by: id) {
                    return other.color == piece.color && other.shape == piece.shape
                }
                return false
            }), let matchingWeight = pieceWeights[matchingId] {
                return matchingWeight
            }
            return piece.gridCount
        }
        
        return 1
    }
    
    func generateRandomizedWeights() {
        var weights: [String: Int] = [:]
        let deltas = [1, 1, 2, 2, 3]
        
        let allColors: [PieceColor] = PieceColor.allCases
        
        for color in allColors {
            let piecesOfColor = PieceCatalog.allPieces.filter { $0.color == color }
            
            let normalPieces = piecesOfColor.filter{ !$0.isAnomaly }
            let uniquePieces = piecesOfColor.filter{ $0.isAnomaly }
            
            for piece in uniquePieces {
                weights[piece.id] = piece.gridCount
            }
            
            // shuffle normal pieces
            let shuffledNormalPieces = normalPieces.shuffled()
            
            for (index, piece) in shuffledNormalPieces.enumerated() {
                if index < deltas.count {
                    let delta = deltas[index]
                    
                    // bnobot minimal 1 kg
                    let finalWeight = max(1, piece.gridCount + delta)
                    weights[piece.id] = finalWeight
                } else {
                    weights[piece.id] = piece.gridCount
                }
            }
        }
        
        self.pieceWeights = weights
    }
    
    // mencatat revealed pieces beserta dengan weights
    func recordScannedPiece(_ piece: PieceModel, weight: Int) {
        pieceWeights[piece.id] = weight
        let revealedPiece = RevealedPiece(piece: piece, weight: weight, scannedBy: currentPlayerStatus.name)
        if !revealedPieces.contains(where: { $0.id == piece.id }) {
            revealedPieces.append(revealedPiece)
            Task {
                await lobbyService.publishScannedPiece(revealedPiece)
            }
        }
    }
    
    // Fungsi untuk mencatat item sekaligus memilih tempat (Suitcase / Carry-On)
    func recordItemPlacement(
        piece: PieceModel,
        weight: Int,
        isSuitcase: Bool,
        effectiveWeight: Int? = nil
    ) {
        guard !isBoarded && !isGameOver else { return }
        
        let revealed = RevealedPiece(piece: piece, weight: weight, scannedBy: currentPlayerStatus.name)
        
        // Simpan bobot ke dictionary agar konsisten
        pieceWeights[piece.id] = weight
        
        // 1. Masukin ke carousel HP sendiri kalau belum ada
        if !revealedPieces.contains(where: { $0.id == piece.id }) {
            revealedPieces.append(revealed)
        }
        
        Task {
            await lobbyService.publishScannedPiece(revealed)
        }
        
        // 3. Tambahin bobot HANYA ke tracker HP ini sendiri (berat suitcase/carry-on gak digabung ke HP lain)
        let appliedWeight = effectiveWeight ?? (isZeroWeightHour ? 0 : weight)
        if isSuitcase {
            suitWeight += appliedWeight
        } else {
            carryWeight += appliedWeight
        }
        
        broadcastMyStatus()
    }
    
    // MARK: - Grid Placement & Rearrangement Methods
    
    /// Simpan snapshot kondisi koper sebelum user mulai menata ulang
    func captureGridSnapshotIfNeeded() {
        if snapshotSuitcaseGrid == nil {
            snapshotSuitcaseGrid = suitcaseGrid
        }
        if snapshotCarryOnGrid == nil {
            snapshotCarryOnGrid = carryOnGrid
        }
        if snapshotSuitWeight == nil {
            snapshotSuitWeight = suitWeight
        }
        if snapshotCarryWeight == nil {
            snapshotCarryWeight = carryWeight
        }
    }
    
    /// Menambahkan barang baru hasil scan ke area staging
    func stageScannedPiece(_ piece: PieceModel, weight: Int, targetLuggage: LuggageType? = nil) {
        guard !isPieceFromClosedStore(piece) else { return }
        captureGridSnapshotIfNeeded()
        let effectiveWeight = isZeroWeightHour ? 0 : weight
        stagingWeight = effectiveWeight
        // Hapus barang scan lama yang belum ditaruh jika ada, pertahankan barang yang sedang ditata ulang
        consumeTurnActionQuota()
        stagedItems.append(
            StagedItem(
                id: UUID(),
                piece: piece,
                weight: effectiveWeight,
                rotation: .deg0,
                lockedLuggage: targetLuggage,
                isAlreadyCountedInWeight: false
            )
        )
    }
    
    /// Mengeluarkan kepingan yang sudah ada di dalam koper kembali ke area staging untuk ditata ulang
    func removePlacedPieceToStaging(_ placedPiece: PlacedPiece) {
        captureGridSnapshotIfNeeded()
        if placedPiece.assignedLuggage == .suitcase {
            suitcaseGrid.placedPieces.removeAll { $0.id == placedPiece.id }
        } else {
            carryOnGrid.placedPieces.removeAll { $0.id == placedPiece.id }
        }
        
        let contribution = placedPieceWeightContributions[placedPiece.id]
            ?? weight(for: placedPiece.piece.id)

        if placedPiece.assignedLuggage == .suitcase {
            suitWeight = max(0, suitWeight - contribution)
        } else {
            carryWeight = max(0, carryWeight - contribution)
        }

        let item = StagedItem(
            id: placedPiece.id,
            piece: placedPiece.piece,
            weight: contribution,
            rotation: placedPiece.rotation,
            lockedLuggage: nil,
            isAlreadyCountedInWeight: true,
            weightLuggage: placedPiece.assignedLuggage
        )
        if !stagedItems.contains(where: { $0.id == item.id }) {
            stagedItems.append(item)
            broadcastMyStatus()
        }
    }
    
    /// Memutar kepingan yang sedang berada di area staging
    func rotateStagedItem(id: UUID) {
        guard let index = stagedItems.firstIndex(where: { $0.id == id }) else { return }
        stagedItems[index].rotation = stagedItems[index].rotation.next
    }
    
    /// Menaruh kepingan dari staging (baik hasil scan baru maupun tata ulang) ke koper
    @discardableResult
    func placeStagedItem(
        id: UUID,
        at origin: GridCoordinate,
        into luggage: LuggageType
    ) -> Bool {
        guard let index = stagedItems.firstIndex(where: { $0.id == id }) else { return false }
        let item = stagedItems[index]
        
        // Container lock: jika terikat ke koper tertentu, tidak boleh pindah ke koper lain
        if let locked = item.lockedLuggage, locked != luggage {
            return false
        }
        
        let targetGrid = (luggage == .suitcase) ? suitcaseGrid : carryOnGrid
        guard LuggagePlacementEngine.canPlace(
            piece: item.piece,
            at: origin,
            rotation: item.rotation,
            in: targetGrid
        ) else {
            return false
        }
        
        let placed = PlacedPiece(
            id: item.id,
            piece: item.piece,
            origin: origin,
            rotation: item.rotation,
            assignedLuggage: luggage
        )
        
        if luggage == .suitcase {
            suitcaseGrid.placedPieces.append(placed)
        } else {
            carryOnGrid.placedPieces.append(placed)
        }
        
        // Hanya tambahkan bobot jika barang ini baru di-scan (belum dihitung sebelumnya)
        if !item.isAlreadyCountedInWeight {
            let catalogWeight = self.weight(for: item.piece.id)
            recordItemPlacement(
                piece: item.piece,
                weight: catalogWeight,
                isSuitcase: luggage == .suitcase,
                effectiveWeight: item.weight
            )
            placedPieceWeightContributions[placed.id] = item.weight
        } else {
            let contribution = placedPieceWeightContributions[item.id]
                ?? weight(for: item.piece.id)

            if luggage == .suitcase {
                suitWeight += contribution
            } else {
                carryWeight += contribution
            }

            placedPieceWeightContributions[item.id] = contribution
            broadcastMyStatus()
        }
        
        stagedItems.remove(at: index)
        if stagedItems.isEmpty {
            stagingWeight = nil
            snapshotSuitcaseGrid = nil
            snapshotCarryOnGrid = nil
            snapshotSuitWeight = nil
            snapshotCarryWeight = nil
        }
        return true
    }
    
    /// Membatalkan barang yang belum dipasang & memulihkan barang koper yang sedang dikeluarkan ke staging
    func cancelUnplacedStagingAndRestoreGrid() {
        if let savedSuitcase = snapshotSuitcaseGrid {
            suitcaseGrid = savedSuitcase
        }
        if let savedCarryOn = snapshotCarryOnGrid {
            carryOnGrid = savedCarryOn
        }
        if let savedSuitWeight = snapshotSuitWeight {
            suitWeight = savedSuitWeight
        }
        if let savedCarryWeight = snapshotCarryWeight {
            carryWeight = savedCarryWeight
        }
        stagedItems.removeAll()
        stagingWeight = nil
        snapshotSuitcaseGrid = nil
        snapshotCarryOnGrid = nil
        snapshotSuitWeight = nil
        snapshotCarryWeight = nil
        broadcastMyStatus()
    }
    
    /// Commit kondisi koper saat semua staging sudah masuk
    func commitGridSession() {
        snapshotSuitcaseGrid = nil
        snapshotCarryOnGrid = nil
        snapshotSuitWeight = nil
        snapshotCarryWeight = nil
    }
    
    /// Menaruh kepingan pertama dari staging ke koper tujuan (kompatibilitas)
    @discardableResult
    func placeStagingPiece(
        at origin: GridCoordinate,
        rotation: LuggageRotation,
        into luggage: LuggageType
    ) -> Bool {
        guard let first = stagedItems.first else { return false }
        stagedItems[0].rotation = rotation
        return placeStagedItem(id: first.id, at: origin, into: luggage)
    }
    
    /// Menggeser/menata ulang kepingan yang sudah ada di dalam koper yang sama
    @discardableResult
    func movePlacedPiece(
        _ placedPiece: PlacedPiece,
        to newOrigin: GridCoordinate,
        rotation: LuggageRotation? = nil
    ) -> Bool {
        let targetRotation = rotation ?? placedPiece.rotation
        let targetGrid = (placedPiece.assignedLuggage == .suitcase) ? suitcaseGrid : carryOnGrid
        
        guard LuggagePlacementEngine.canPlace(
            piece: placedPiece.piece,
            at: newOrigin,
            rotation: targetRotation,
            in: targetGrid,
            ignoringPieceId: placedPiece.id
        ) else {
            return false
        }
        
        if placedPiece.assignedLuggage == .suitcase {
            if let index = suitcaseGrid.placedPieces.firstIndex(where: { $0.id == placedPiece.id }) {
                suitcaseGrid.placedPieces[index].origin = newOrigin
                suitcaseGrid.placedPieces[index].rotation = targetRotation
            }
        } else {
            if let index = carryOnGrid.placedPieces.firstIndex(where: { $0.id == placedPiece.id }) {
                carryOnGrid.placedPieces[index].origin = newOrigin
                carryOnGrid.placedPieces[index].rotation = targetRotation
            }
        }
        
        if stagedItems.isEmpty {
            snapshotSuitcaseGrid = suitcaseGrid
            snapshotCarryOnGrid = carryOnGrid
        }
        
        return true
    }

    /// Memindahkan kepingan yang sudah terpasang ke koper lain dan memindahkan bobotnya.
    @discardableResult
    func transferPlacedPiece(
        _ placedPiece: PlacedPiece,
        to luggage: LuggageType,
        at newOrigin: GridCoordinate,
        rotation: LuggageRotation? = nil
    ) -> Bool {
        guard luggage != placedPiece.assignedLuggage else {
            return movePlacedPiece(placedPiece, to: newOrigin, rotation: rotation)
        }

        let targetRotation = rotation ?? placedPiece.rotation
        let targetGrid = luggage == .suitcase ? suitcaseGrid : carryOnGrid
        guard LuggagePlacementEngine.canPlace(
            piece: placedPiece.piece,
            at: newOrigin,
            rotation: targetRotation,
            in: targetGrid
        ) else {
            return false
        }

        let contribution = placedPieceWeightContributions[placedPiece.id]
            ?? weight(for: placedPiece.piece.id)

        if placedPiece.assignedLuggage == .suitcase {
            guard let index = suitcaseGrid.placedPieces.firstIndex(where: { $0.id == placedPiece.id }) else {
                return false
            }
            suitcaseGrid.placedPieces.remove(at: index)
            suitWeight = max(0, suitWeight - contribution)
            carryOnGrid.placedPieces.append(
                PlacedPiece(
                    id: placedPiece.id,
                    piece: placedPiece.piece,
                    origin: newOrigin,
                    rotation: targetRotation,
                    assignedLuggage: luggage
                )
            )
            carryWeight += contribution
        } else {
            guard let index = carryOnGrid.placedPieces.firstIndex(where: { $0.id == placedPiece.id }) else {
                return false
            }
            carryOnGrid.placedPieces.remove(at: index)
            carryWeight = max(0, carryWeight - contribution)
            suitcaseGrid.placedPieces.append(
                PlacedPiece(
                    id: placedPiece.id,
                    piece: placedPiece.piece,
                    origin: newOrigin,
                    rotation: targetRotation,
                    assignedLuggage: luggage
                )
            )
            suitWeight += contribution
        }

        if stagedItems.isEmpty {
            snapshotSuitcaseGrid = suitcaseGrid
            snapshotCarryOnGrid = carryOnGrid
            snapshotSuitWeight = suitWeight
            snapshotCarryWeight = carryWeight
        }
        broadcastMyStatus()
        return true
    }
    
    /// Memutar kepingan di dalam koper (melompati sudut yang mentok & wall-kick)
    @discardableResult
    func rotatePlacedPiece(_ placedPiece: PlacedPiece) -> Bool {
        let targetGrid = (placedPiece.assignedLuggage == .suitcase) ? suitcaseGrid : carryOnGrid
        guard let result = LuggagePlacementEngine.findNextValidRotation(for: placedPiece, in: targetGrid) else {
            return false
        }
        return movePlacedPiece(placedPiece, to: result.origin, rotation: result.rotation)
    }
    
    // MARK: - Jastip Validation
    /// Semua piece yang saat ini sudah masuk ke koper (Suitcase + Carry-on)
    var allLuggagePieces: [PieceModel] {
        (suitcaseGrid.placedPieces + carryOnGrid.placedPieces).map { $0.piece }
    }
    
    /// Cek apakah suatu order sudah terpenuhi oleh barang di koper
    func isOrderFulfilled(_ order: JastipOrderModel) -> Bool {
        order.isFulfilled(by: allLuggagePieces)
    }

    /// Daftar piece dari koper yang memenuhi slot pada order tertentu
    func fulfilledPieces(for order: JastipOrderModel) -> [PieceModel] {
        order.fulfilledPieces(from: allLuggagePieces)
    }
    
    // MARK: - Automated Scoring Helpers
    
    
    
    /// Jumlah sel terisi di Koper Besar (Suitcase, max 15)
    var suitcaseFilledCells: Int {
        LuggagePlacementEngine.occupiedCoordinates(in: suitcaseGrid).count
    }
    
    /// Jumlah sel terisi di Koper Jinjing (Carry-On, max 4)
    var carryOnFilledCells: Int {
        LuggagePlacementEngine.occupiedCoordinates(in: carryOnGrid).count
    }
    
    /// Total poin dari grid koper yang terisi (1 sel = 1 pt)
    var totalGridPoints: Int {
        suitcaseFilledCells + carryOnFilledCells
    }
    
    /// Perfect Shape: Suitcase terisi penuh 15/15 sel
    var isSuitcasePerfectShape: Bool {
        suitcaseFilledCells == 15
    }
    
    /// Perfect Shape: Carry-On terisi penuh 4/4 sel
    var isCarryOnPerfectShape: Bool {
        carryOnFilledCells == 4
    }
    
    /// Daftar order jastip yang berhasil diselesaikan di koper
    var completedJastipOrders: [JastipOrderModel] {
        (sharedJastipOrders + personalJastipOrders).filter { order in
            order.isFulfilled(by: allLuggagePieces)
        }
    }
    
    var incompletePersonalJastipOrders: [JastipOrderModel] {
        personalJastipOrders.filter { order in
            order.isPersonal && !order.isFulfilled(by: allLuggagePieces)
        }
    }


    /// Total poin dari order jastip yang selesai
    var totalCompletedJastipPoints: Int {
        completedJastipOrders.reduce(0) { $0 + $1.points }
    }
    
    var totalIncompletePersonalPenalty: Int { // atau tipe data dari points
        var total = 0
        for item in incompletePersonalJastipOrders {
            total += item.points
        }
        return total
    }

    /// Total overweight penalty (-1 pt / kg)
    var totalOverweightPenalty: Int {
        let suitcaseOver = max(0, suitWeight - displayedAirlineCard.maxCapacityKg)
        let carryOnOver = max(0, carryWeight - displayedAirlineCard.maxCarryOnKg)
        return suitcaseOver + carryOnOver
    }
    
    /// Total pemasukan poin (Grid + Jastip + Bonus Weight & Shape)
    var calculatedIncome: Int {
        let isSuitcasePerfectWeight = displayedAirlineCard.maxCapacityKg > 0 && suitWeight == displayedAirlineCard.maxCapacityKg
        let isCarryOnPerfectWeight = displayedAirlineCard.maxCarryOnKg > 0 && carryWeight == displayedAirlineCard.maxCarryOnKg
        let weightBonus = (isSuitcasePerfectWeight ? 3 : 0) + (isCarryOnPerfectWeight ? 2 : 0)
        let shapeBonus = (isSuitcasePerfectShape ? 2 : 0) + (isCarryOnPerfectShape ? 1 : 0)
        return totalGridPoints + totalCompletedJastipPoints + weightBonus + shapeBonus
    }
    
    /// Total penalti (Dropped block + Overweight)
    var calculatedPenalty: Int {
        if isSoloExhibition { return 0 }
        return droppedBlockKg + totalOverweightPenalty + totalIncompletePersonalPenalty
    }
    
    /// Daftar klasemen akhir seluruh pemain (diurutkan dari Total tertinggi)
    private var liveFinalStandings: [PlayerStandingModel] {
        let localID = lobbyService.currentPlayerID ?? "local_player"
        var map: [String: PlayerStandingModel] = [:]

        map[localID] = PlayerStandingModel(
            id: localID,
            name: currentPlayerStatus.name,
            income: calculatedIncome,
            penalty: calculatedPenalty
        )

        if let lobbyPlayers = lobbyService.lobby?.players {
            for player in lobbyPlayers where player.id != localID {
                let synced = remotePlayers[player.id]
                map[player.id] = PlayerStandingModel(
                    id: player.id,
                    name: synced?.name ?? player.name,
                    income: synced?.income ?? 0,
                    penalty: synced?.penalty ?? 0
                )
            }
        }

        for synced in remotePlayers.values where synced.peerId != localID {
            if map[synced.peerId] == nil {
                map[synced.peerId] = PlayerStandingModel(
                    id: synced.peerId,
                    name: synced.name,
                    income: synced.income,
                    penalty: synced.penalty
                )
            } else if synced.income != 0 || synced.penalty != 0 {
                map[synced.peerId] = PlayerStandingModel(
                    id: synced.peerId,
                    name: synced.name,
                    income: synced.income,
                    penalty: synced.penalty
                )
            }
        }

        return Array(map.values).sorted {
            if $0.total != $1.total {
                return $0.total > $1.total
            }
            if $0.income != $1.income {
                return $0.income > $1.income
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    var finalStandings: [PlayerStandingModel] {
        finalStandingsSnapshot ?? liveFinalStandings
    }

    func captureFinalStandingsIfReady() {
        guard finalStandingsSnapshot == nil, areAllPlayersSubmitted else { return }
        finalStandingsSnapshot = liveFinalStandings
    }
    
    /// Apakah semua pemain di room sudah menekan "Finished Playing"
    var areAllPlayersSubmitted: Bool {
        guard isScoreSubmitted else { return false }
        guard let players = lobbyService.lobby?.players, !players.isEmpty else { return true }
        let otherPlayers = players.filter { $0.id != lobbyService.currentPlayerID }
        return otherPlayers.allSatisfy { remotePlayers[$0.id]?.isScoreSubmitted == true }
    }
    
    /// Jumlah pemain yang sudah submit skor
    var submittedPlayerCount: Int {
        let localCount = isScoreSubmitted ? 1 : 0
        guard let players = lobbyService.lobby?.players else { return localCount }
        let otherCount = players.filter { $0.id != lobbyService.currentPlayerID && remotePlayers[$0.id]?.isScoreSubmitted == true }.count
        return localCount + otherCount
    }
    
    /// Total pemain yang ada di room
    var totalLobbyPlayerCount: Int {
        max(1, lobbyService.lobby?.players.count ?? 1)
    }
    
}
