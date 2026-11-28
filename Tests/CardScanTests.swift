import XCTest
@testable import Vault

final class CardScanTests: XCTestCase {
    func testVisaFrontOfCard() {
        let lines = ["CHASE", "SAPPHIRE PREFERRED", "4111 1111 1111 1111", "VALID THRU 08/29", "DAVID A MILLER", "VISA"]
        let r = CardScan.parse(lines)
        XCTAssertEqual(r?.number, "4111111111111111")
        XCTAssertEqual(r?.expires, "08/29")
        XCTAssertEqual(r?.name, "David A Miller")
        XCTAssertEqual(r?.brand, "Visa")
    }

    func testNumberSplitAcrossLinesAndMisreadLetters() {
        let lines = ["5555", "5555", "5555", "4444", "GOOD THRU", "12/2031"]
        XCTAssertEqual(CardScan.parse(lines)?.number, "5555555555554444")
        XCTAssertEqual(CardScan.parse(lines)?.expires, "12/31")
        XCTAssertEqual(CardScan.parse(["4111 1111 1111 111I"])?.number, "4111111111111111")   // I read as 1
    }

    func testAmexAndValidFromDate() {
        let lines = ["AMERICAN EXPRESS", "3782 822463 10005", "MEMBER SINCE 15", "VALID FROM 01/22 THRU 06/27", "JANE Q PUBLIC"]
        let r = CardScan.parse(lines)
        XCTAssertEqual(r?.number, "378282246310005")
        XCTAssertEqual(r?.brand, "American Express")
        XCTAssertEqual(r?.expires, "06/27")      // the later date, not "valid from"
        XCTAssertEqual(r?.name, "Jane Q Public")
    }

    func testRejectsNumbersThatFailTheCheck() {
        XCTAssertNil(CardScan.parse(["4111 1111 1111 1112", "CUSTOMER SERVICE 1 800 555 0100"]))
    }

    func testDriversLicenseBarcode() {
        let raw = "@\n\u{1e}\rANSI 636010090002DL00410279ZF03200008DLDAQD123456789012\nDCSMILLER\nDACDAVID\nDADALAN\nDBA08152030\nDBB04011980\nDAG100 MAIN ST\nDAIMIAMI\nDAJFL\nDAK331310000  \n"
        let r = LicenseScan.parse(raw)
        XCTAssertEqual(r?.number, "D123456789012")
        XCTAssertEqual(r?.name, "David Alan Miller")
        XCTAssertEqual(r?.expires, "08/15/2030")
        XCTAssertEqual(r?.birthDate, "04/01/1980")
        XCTAssertEqual(r?.state, "FL")
        XCTAssertNil(LicenseScan.parse("https://example.com"))
    }
}
