import Foundation

struct ExhibitionPieceSeed {
    let pieceID: String
    let luggage: LuggageType
    let origin: GridCoordinate
    let rotation: LuggageRotation
    let weight: Int
}

struct ExhibitionOrderSet {
    let sharedOrders: [JastipOrderModel]
}

enum ExhibitionScenario: Int, CaseIterable, Identifiable {
    case case1
    case case2
    case case3

    var id: Int { rawValue }

    static var randomCase: ExhibitionScenario {
        allCases.randomElement() ?? .case1
    }

    var airlineCard: AirlineCardModel {
        switch self {
        case .case1:
            AirlineCardModel(id: "exhibition-case-1", airlineName: "Honu Air", maxCapacityKg: 17, maxCarryOnKg: 5, departureTime: "16:00")
        case .case2:
            AirlineCardModel(id: "exhibition-case-2", airlineName: "Fuji Express", maxCapacityKg: 21, maxCarryOnKg: 6, departureTime: "16:00")
        case .case3:
            AirlineCardModel(id: "exhibition-case-3", airlineName: "Seoul Airways", maxCapacityKg: 18, maxCarryOnKg: 7, departureTime: "16:00")
        }
    }

    var startingHour: Int {
        self == .case1 || self == .case2 ? 13 : 13
    }

    var daysToGo: Int { 0 }

    var startingPieces: [ExhibitionPieceSeed] {
        switch self {
        case .case1:
            [
                ExhibitionPieceSeed(pieceID: "JASTIP1-8", luggage: .suitcase, origin: GridCoordinate(x: 0, y: 0), rotation: .deg0, weight: 4),
                ExhibitionPieceSeed(pieceID: "JASTIP4-3", luggage: .suitcase, origin: GridCoordinate(x: 1, y: 2), rotation: .deg0, weight: 3),
                ExhibitionPieceSeed(pieceID: "JASTIP3-2", luggage: .suitcase, origin: GridCoordinate(x: 0, y: 4), rotation: .deg0, weight: 2),
                ExhibitionPieceSeed(pieceID: "JASTIP2-8", luggage: .carryOn, origin: GridCoordinate(x: 0, y: 0), rotation: .deg0, weight: 4)
            ]
        case .case2:
            [
                ExhibitionPieceSeed(pieceID: "JASTIP4-3", luggage: .suitcase, origin: GridCoordinate(x: 0, y: 0), rotation: .deg0, weight: 3),
                ExhibitionPieceSeed(pieceID: "JASTIP1-2", luggage: .suitcase, origin: GridCoordinate(x: 1, y: 0), rotation: .deg0, weight: 2),
                ExhibitionPieceSeed(pieceID: "JASTIP5-2", luggage: .suitcase, origin: GridCoordinate(x: 0, y: 3), rotation: .deg0, weight: 2),
                ExhibitionPieceSeed(pieceID: "JASTIP2-8", luggage: .carryOn, origin: GridCoordinate(x: 0, y: 0), rotation: .deg0, weight: 4)
            ]
        case .case3:
            [
                ExhibitionPieceSeed(pieceID: "JASTIP3-3", luggage: .suitcase, origin: GridCoordinate(x: 0, y: 0), rotation: .deg0, weight: 3),
                ExhibitionPieceSeed(pieceID: "JASTIP4-7", luggage: .suitcase, origin: GridCoordinate(x: 2, y: 0), rotation: .deg90, weight: 4),
                ExhibitionPieceSeed(pieceID: "JASTIP5-2", luggage: .suitcase, origin: GridCoordinate(x: 0, y: 3), rotation: .deg0, weight: 2),
                ExhibitionPieceSeed(pieceID: "JASTIP1-8", luggage: .carryOn, origin: GridCoordinate(x: 0, y: 0), rotation: .deg0, weight: 4)
            ]
        }
    }

    private var sharedOrderKeys: [String] {
        switch self {
        case .case1: ["hannah", "molly", "billie", "jake"]
        case .case2: ["elliott", "hannah", "molly", "jude"]
        case .case3: ["roxanne", "billie", "jake", "enzo"]
        }
    }

    var additionalWeightOverrides: [String: Int] { [:] }

    func makeOrderSet(startingWith pieces: [PieceModel]) -> ExhibitionOrderSet? {
        let allOrders = JastipOrderCatalog.allOrders
        let sharedOrders = sharedOrderKeys.compactMap { key in
            allOrders.first { $0.orderKey == key }
        }
        guard sharedOrders.count == sharedOrderKeys.count else {
            return nil
        }

        return ExhibitionOrderSet(sharedOrders: sharedOrders.shuffled())
    }
}
