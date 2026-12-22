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

final class FieldFormatTests: XCTestCase {
    func testCards() {
        XCTAssertEqual(FieldFormat.card("4111111111111111"), "4111 1111 1111 1111")
        XCTAssertEqual(FieldFormat.card("5555-5555-5555-4444"), "5555 5555 5555 4444")
        XCTAssertEqual(FieldFormat.card("6011111111111117"), "6011 1111 1111 1117")
        XCTAssertEqual(FieldFormat.card("378282246310005"), "3782 822463 10005")
        XCTAssertEqual(FieldFormat.card("41111"), "4111 1")
    }
    func testSSN() {
        XCTAssertEqual(FieldFormat.ssn("123456789"), "123-45-6789")
        XCTAssertEqual(FieldFormat.apply("123456789", label: "Number", kind: .identity, idType: "Social Security"), "123-45-6789")
        XCTAssertEqual(FieldFormat.apply("D1234567", label: "Number", kind: .identity, idType: "Driver's license"), "D1234567")
    }
    func testBirthDates() {
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(FieldFormat.date("4/1/1980", locale: us), "04/01/1980")
        XCTAssertEqual(FieldFormat.date("1980-04-01", locale: us), "04/01/1980")
        XCTAssertEqual(FieldFormat.date("04011980", locale: us), "04/01/1980")
        XCTAssertEqual(FieldFormat.date("4/1/80", locale: us), "04/01/1980")
        XCTAssertEqual(FieldFormat.date("04/0", locale: us), "04/0")
    }
    /// Spain and Mexico write the day first: 1 April 1980 is 01/04/1980.
    func testBirthDatesDayFirst() {
        for id in ["es_ES", "es_MX"] {
            let es = Locale(identifier: id)
            XCTAssertTrue(FieldFormat.dayFirst(es), id)
            XCTAssertEqual(FieldFormat.date("1/4/1980", locale: es), "01/04/1980")
            XCTAssertEqual(FieldFormat.date("1980-04-01", locale: es), "01/04/1980")
            XCTAssertEqual(FieldFormat.date("01041980", locale: es), "01/04/1980")
            XCTAssertEqual(FieldFormat.date("25/12/80", locale: es), "25/12/1980")
            XCTAssertEqual(FieldFormat.date("12/25/1980", locale: es), "12/25/1980", "no month 25: left alone")
        }
        XCTAssertFalse(FieldFormat.dayFirst(Locale(identifier: "en_US")))
        XCTAssertFalse(FieldFormat.dayFirst(Locale(identifier: "es_US")) && FieldFormat.dayFirst(Locale(identifier: "en_US")))
    }
}
