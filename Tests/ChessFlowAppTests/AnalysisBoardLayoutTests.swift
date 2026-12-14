import AppKit
import ChessDomain
import SwiftUI
import XCTest
import ChessRules
@testable import ChessFlowApp

final class AnalysisBoardLayoutTests: XCTestCase {
    @MainActor
    func testRenderedCardIgnoresStoredTopicInBothStates() throws {
        let plies = try PGNGame.parse("1.e4 e5 1-0").plies
        let move = try XCTUnwrap(plies.first)
        var observation = AnalysisObservation(gameKey: "test", ply: 1, fen: move.fenBefore, fenAfter: move.fenAfter,
                                              before: .centipawns(100), after: .centipawns(-100), bestVariation: ["d2d4"],
                                              playedContinuation: ["e7e5"], confirmed: true, topic: .fork, explanation: "")
        func bitmap(expanded: Bool) throws -> NSBitmapImageRep {
            let card = AnalysisObservationCard(observation: observation, plies: plies, side: .white,
                                               expanded: expanded, toggle: {})
            let renderer = ImageRenderer(content: card.frame(width: 280).background(.white))
            return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        }

        let collapsed = try bitmap(expanded: false)
        let expanded = try bitmap(expanded: true)
        XCTAssertEqual(expanded.pixelsHigh, collapsed.pixelsHigh)
        observation.topic = nil
        XCTAssertEqual(try bitmap(expanded: false).tiffRepresentation, collapsed.tiffRepresentation)
        XCTAssertEqual(try bitmap(expanded: true).tiffRepresentation, expanded.tiffRepresentation)
    }

    @MainActor
    func testLongExplanationKeepsBoardAndNavigationVisibleAsPanelResizes() throws {
        let explanation = String(repeating: "Проверенный вариант Stockfish. ", count: 80)
        for (width, height) in [(360, 410), (510, 650)] {
            let renderer = ImageRenderer(content: AnalysisReplayPanel(
                sections: [.init(title: "Что видно в вариантах", text: explanation)]
            ) { _ in
                AnalysisBoardLayout {
                    Color.red.frame(height: 24)
                    Color.purple
                    Color.green
                    Color.blue.frame(height: 56)
                }
            }
            .background(.black)
            .frame(width: CGFloat(width), height: CGFloat(height)))
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            let boardArea = Int(Double(height) * 0.67)
            XCTAssertEqual(bitmap.pixelsHigh, height)
            XCTAssertGreaterThan(try component(bitmap, x: width / 2, y: 12).redComponent, 0.7)
            XCTAssertGreaterThan(try component(bitmap, x: width / 2, y: boardArea - 75).greenComponent, 0.7)
            XCTAssertGreaterThan(try component(bitmap, x: width / 2, y: boardArea - 20).blueComponent, 0.7)
            XCTAssertLessThan(try component(bitmap, x: 1, y: height - 20).blueComponent, 0.2)
        }
    }

    @MainActor
    func testReplayPanelWithoutExplanationLeavesRoomForBoardNavigation() throws {
        let panel = AnalysisReplayPanel(sections: []) { _ in
            AnalysisBoardLayout {
                Color.red.frame(height: 24)
                Color.purple
                Color.green
                Color.blue.frame(height: 56)
            }
        }
        let renderer = ImageRenderer(content: panel.frame(width: 400, height: 260).background(.black))
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        XCTAssertGreaterThan(try component(bitmap, x: 200, y: 240).blueComponent, 0.7)
    }

    @MainActor
    func testShortViewportFitsSquareBoardBetweenPickerAndNavigation() throws {
        let renderer = ImageRenderer(content: AnalysisBoardLayout {
            Color.red.frame(height: 24)
            Color.purple
            Color.green
            Color.blue.frame(height: 64)
        }
        .background(.black)
        .frame(width: 400, height: 260))
        let image = try XCTUnwrap(renderer.cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)

        XCTAssertEqual(image.width, 400)
        XCTAssertEqual(image.height, 260)
        XCTAssertGreaterThan(try component(bitmap, x: 200, y: 12).redComponent, 0.7)
        XCTAssertGreaterThan(try component(bitmap, x: 200, y: 80).greenComponent, 0.7)
        XCTAssertLessThan(try component(bitmap, x: 90, y: 80).greenComponent, 0.2)
        XCTAssertGreaterThan(try component(bitmap, x: 116, y: 80).blueComponent, 0.4)
        XCTAssertGreaterThan(try component(bitmap, x: 200, y: 240).blueComponent, 0.7)
    }

    @MainActor
    func testPositiveScoreGivesMoreSpaceToThePlayersColor() throws {
        for side: ChessSide in [.white, .black] {
            let view = AnalysisEvaluationBar(score: .centipawns(200), side: side)
            let renderer = ImageRenderer(content: view.frame(width: 34, height: 160))
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            let upper = try component(bitmap, x: 15, y: 25).redComponent
            let lower = try component(bitmap, x: 15, y: 70).redComponent
            if side == .white {
                XCTAssertLessThan(upper, lower)
            } else {
                XCTAssertGreaterThan(upper, lower)
            }
        }
    }

    @MainActor
    func testMissingEvaluationDiffersFromEqualityAndMateHasAWinningSide() {
        XCTAssertNil(AnalysisEvaluationBar(score: nil, side: .black).playerShare)
        XCTAssertEqual(AnalysisEvaluationBar(score: .centipawns(0), side: .black).playerShare, 0.5)
        XCTAssertEqual(AnalysisEvaluationBar(score: .mate(4), side: .black).playerShare, 1)
        XCTAssertEqual(AnalysisEvaluationBar(score: .checkmate(winning: false), side: .black).playerShare, 0)
        XCTAssertNil(AnalysisEvaluationBar(score: .mate(0), side: .black).playerShare)
    }

    @MainActor
    func testEvaluationLabelSignFollowsWhiteRegardlessOfBoardOrientation() {
        XCTAssertEqual(AnalysisEvaluationBar(score: .centipawns(177), side: .white).label, "+1,77")
        XCTAssertEqual(AnalysisEvaluationBar(score: .centipawns(-177), side: .black).label, "+1,77")
        XCTAssertEqual(AnalysisEvaluationBar(score: .centipawns(-177), side: .white).label, "-1,77")
        XCTAssertEqual(AnalysisEvaluationBar(score: .centipawns(177), side: .black).label, "-1,77")
        XCTAssertEqual(AnalysisEvaluationBar(score: .centipawns(0), side: .black).label, "0,00")
        XCTAssertEqual(AnalysisEvaluationBar(score: .mate(-3), side: .black).label, "+М3")
        XCTAssertEqual(AnalysisEvaluationBar(score: .checkmate(winning: true), side: .black).label, "−М")
    }

    @MainActor
    func testRenderedBoardHighlightsOriginAndDestinationForBothOrientations() throws {
        let start = try ChessPosition(fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1")
        let step = try start.replayStep(uci: "e2e4")
        for side: ChessSide in [.white, .black] {
            let plain = try boardImage(ChessReplayBoard(position: step.position, side: side))
            let highlighted = try boardImage(ChessReplayBoard(position: step.position, side: side, lastMove: step))
            let x = side == .white ? 134 : 102
            let fromY = side == .white ? 198 : 38
            let toY = side == .white ? 134 : 102
            let origin = try component(highlighted, x: x, y: fromY)
            let destination = try component(highlighted, x: x, y: toY)

            XCTAssertNotEqual(origin, try component(plain, x: x, y: fromY))
            XCTAssertNotEqual(destination, try component(plain, x: x, y: toY))
            XCTAssertNotEqual(origin, destination)
            XCTAssertEqual(try component(highlighted, x: x + 32, y: toY),
                           try component(plain, x: x + 32, y: toY))
        }
    }

    @MainActor
    private func boardImage(_ board: ChessReplayBoard) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: board.frame(width: 256, height: 256))
        return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
    }

    private func component(_ bitmap: NSBitmapImageRep, x: Int, y: Int) throws -> NSColor {
        try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
    }
}
