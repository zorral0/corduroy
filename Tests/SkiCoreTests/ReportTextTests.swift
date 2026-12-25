import Foundation
@testable import SkiCore
import Testing

struct ReportTextTests {
    /// Laid out the way resort pages come out when copied. What's open here is made up.
    private let page = """
    Updated 3 minutes ago
    3 / 9
    OPEN TRAILS
    TRAILS & LIFTS
    ALPINE TOURING & SNOWSHOEING
    LIFTS
    2/4 OPEN
    SHOW CLOSED
    SOUTH SIDE

    TÉLÉCABINE EXPRESS

    8:30 AM—3:30 PM

    OPEN

    TGV

    CLOSED

    TAPIS MAGIQUE ÉQUILIBRE 1

    OPEN

    TRAILS
    ALPINE TOURING ONLY
    SHOW CLOSED
    CHARRON

    CLOSED

    KANDAHAR

    OPEN

    LES RAPIDES

    OPEN

    NANSEN

    OPEN SKI & RIDE SCHOOL ONLY

    RYAN BAS

    HOLD

    RYAN HAUT

    OPEN

    ALPINE TOURING & SNOWSHOEING

    CHARRON

    OPEN

    ACTIVITIES
    HIKING

    OPEN
    """

    @Test func readsACopiedPage() throws {
        let list = try #require(ReportText.read(page, resort: "Here"))
        #expect(list.lifts.map(\.name) == ["TÉLÉCABINE EXPRESS", "TGV", "TAPIS MAGIQUE ÉQUILIBRE 1"] && list.openLifts == 2)
        #expect(list.trails?.count == 6 && list.trails?.filter { $0.state == .open }.map(\.name) == ["KANDAHAR", "LES RAPIDES", "RYAN HAUT"])
        let open = MountainStatus.named(in: list, trails: ["Charron", "Kandahar", "Les Rapides Bas", "Nansen", "Nansen Haut", "Ryan Bas", "Ryan Haut"], lifts: ["Télécabine Express", "TGV"])
        #expect(open.trails == ["Kandahar", "Les Rapides Bas", "Ryan Haut"] && open.lifts == ["Télécabine Express"])
    }

    @Test func readsOneLineAndFrench() throws {
        let line = try #require(ReportText.read("Pistes\nCharron Ouverte\nKandahar - Fermée\nLa Crête\tOuverte", resort: "Ici"))
        #expect(line.trails?.map(\.state) == [.open, .closed, .open] && line.trails?.map(\.name) == ["Charron", "Kandahar", "La Crête"] && line.lifts.isEmpty)
    }

    @Test func leavesOtherTextAlone() {
        #expect(ReportText.read("See you at 9:00 by the gondola", resort: "") == nil && ReportText.read("", resort: "") == nil)
    }
}
