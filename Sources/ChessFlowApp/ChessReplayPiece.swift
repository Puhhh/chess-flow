import SwiftUI
import ChessRules

struct ChessReplayPiece: View {
    let piece: ChessPiece

    var body: some View {
        Canvas { context, size in
            var context = context
            context.scaleBy(x: size.width / 48, y: size.height / 48)
            let light = piece.side == .white
            let body = light ? Color(red: 0.99, green: 0.97, blue: 0.92)
                             : Color(red: 0.28, green: 0.30, blue: 0.33)
            let base = light ? Color(red: 0.87, green: 0.84, blue: 0.77)
                             : Color(red: 0.41, green: 0.43, blue: 0.47)
            let outline = Color(red: 0.12, green: 0.13, blue: 0.15)
            let details = light ? outline : base
            let stroke = StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round)
            let figure = silhouette(piece.kind)
            let plinth = polygon([(12, 38), (36, 38), (40, 41), (40, 44), (8, 44), (8, 41)])

            context.fill(figure, with: .color(body))
            context.stroke(figure, with: .color(outline), style: stroke)
            context.fill(plinth, with: .color(base))
            context.stroke(plinth, with: .color(outline), style: stroke)
            context.stroke(markings(piece.kind), with: .color(details), style: stroke)
        }
    }

    private func silhouette(_ kind: ChessPieceKind) -> Path {
        switch kind {
        case .pawn:
            return Path { path in
                path.move(to: point(17, 16))
                path.addQuadCurve(to: point(24, 9), control: point(17, 9))
                path.addQuadCurve(to: point(31, 16), control: point(31, 9))
                path.addQuadCurve(to: point(28, 22), control: point(31, 20))
                path.addQuadCurve(to: point(36, 38), control: point(28, 32))
                path.addLine(to: point(12, 38))
                path.addQuadCurve(to: point(20, 22), control: point(20, 32))
                path.addQuadCurve(to: point(17, 16), control: point(17, 20))
                path.closeSubpath()
            }
        case .knight:
            return Path { path in
                path.move(to: point(12, 38))
                path.addQuadCurve(to: point(25, 23), control: point(13, 31))
                path.addLine(to: point(13, 28))
                path.addQuadCurve(to: point(8, 23), control: point(9, 27))
                path.addLine(to: point(16, 14))
                path.addLine(to: point(17, 5))
                path.addLine(to: point(24, 10))
                path.addQuadCurve(to: point(38, 27), control: point(36, 13))
                path.addLine(to: point(39, 38))
                path.closeSubpath()
            }
        case .bishop:
            return Path { path in
                path.addEllipse(in: CGRect(x: 21.5, y: 4, width: 5, height: 5))
                path.move(to: point(24, 10))
                path.addQuadCurve(to: point(34, 23), control: point(34, 18))
                path.addQuadCurve(to: point(29, 30), control: point(34, 27))
                path.addLine(to: point(34, 38))
                path.addLine(to: point(14, 38))
                path.addLine(to: point(19, 30))
                path.addQuadCurve(to: point(14, 23), control: point(14, 27))
                path.addQuadCurve(to: point(24, 10), control: point(14, 18))
                path.closeSubpath()
            }
        case .rook:
            return polygon([(9, 9), (16, 9), (16, 14), (21, 14), (21, 9), (27, 9),
                            (27, 14), (32, 14), (32, 9), (39, 9), (39, 18), (33, 23),
                            (31, 23), (34, 38), (14, 38), (17, 23), (15, 23), (9, 18)])
        case .queen:
            var crown = polygon([(7, 15), (17, 22), (16, 10), (24, 22), (32, 10),
                                 (31, 22), (41, 15), (33, 32), (33, 38), (15, 38), (15, 32)])
            for (x, y) in [(7.0, 15.0), (16, 10), (32, 10), (41, 15)] {
                crown.addEllipse(in: CGRect(x: x - 2, y: y - 3, width: 4, height: 4))
            }
            return crown
        case .king:
            return Path { path in
                path.addPath(polygon([(22, 4), (26, 4), (26, 9), (31, 9), (31, 13),
                                      (26, 13), (26, 17), (22, 17), (22, 13), (17, 13),
                                      (17, 9), (22, 9)]))
                path.move(to: point(15, 38))
                path.addLine(to: point(15, 31))
                path.addQuadCurve(to: point(10, 21), control: point(10, 27))
                path.addQuadCurve(to: point(24, 20), control: point(12, 12))
                path.addQuadCurve(to: point(38, 21), control: point(36, 12))
                path.addQuadCurve(to: point(33, 31), control: point(38, 27))
                path.addLine(to: point(33, 38))
                path.closeSubpath()
            }
        }
    }

    private func markings(_ kind: ChessPieceKind) -> Path {
        Path { path in
            switch kind {
            case .pawn:
                path.move(to: point(20, 22))
                path.addQuadCurve(to: point(28, 22), control: point(24, 24))
            case .knight:
                path.addEllipse(in: CGRect(x: 19, y: 16, width: 1.5, height: 1.5))
                path.move(to: point(27, 14))
                path.addQuadCurve(to: point(33, 28), control: point(32, 18))
            case .bishop:
                path.move(to: point(27, 16))
                path.addLine(to: point(22, 23))
                path.move(to: point(19, 30))
                path.addLine(to: point(29, 30))
            case .rook:
                path.move(to: point(17, 23))
                path.addLine(to: point(31, 23))
            case .queen, .king:
                path.move(to: point(16, 32))
                path.addLine(to: point(32, 32))
            }
        }
    }

    private func polygon(_ vertices: [(CGFloat, CGFloat)]) -> Path {
        Path { path in
            path.addLines(vertices.map { point($0.0, $0.1) })
            path.closeSubpath()
        }
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x, y: y)
    }
}
