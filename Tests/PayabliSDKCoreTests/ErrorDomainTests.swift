import CFNetwork
import DeviceCheck
import Foundation
@testable import PayabliSDKCore
import XCTest

final class ErrorDomainTests: XCTestCase {
    /// Each known domain is named from a real error of it, and a decoding error, which bridges to the Cocoa domain,
    /// is named `cocoa`.
    func testEachKnownDomainIsNamedFromARealError() {
        let decoding = DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "x"))
        let rows: [(error: any Error, expected: ErrorDomain)] = [
            (URLError(.timedOut), .url),
            (CocoaError(.fileNoSuchFile), .cocoa),
            (POSIXError(.ENOENT), .posix),
            (NSError(domain: NSOSStatusErrorDomain, code: -50), .osStatus),
            (NSError(domain: kCFErrorDomainCFNetwork as String, code: 1), .cfNetwork),
            (DCError(.invalidKey), .deviceCheck),
            (NSError(domain: "com.payabli.ttp", code: 1), .tapToPay),
            (NSError(domain: "com.payabli.payIn", code: 1), .payIn),
            (NSError(domain: "com.payabli.session", code: 1), .session),
            (CancellationError(), .cancellation),
            (decoding, .cocoa)
        ]

        for row in rows {
            XCTAssertEqual(ErrorDomain(of: row.error), row.expected, "\(row.error)")
        }
    }

    func testTheFrameworkDomainsAreTheTextsCompared() {
        XCTAssertEqual(NSURLErrorDomain, ErrorDomain.url.logDescription)
        XCTAssertEqual(NSCocoaErrorDomain, ErrorDomain.cocoa.logDescription)
        XCTAssertEqual(NSPOSIXErrorDomain, ErrorDomain.posix.logDescription)
        XCTAssertEqual(NSOSStatusErrorDomain, ErrorDomain.osStatus.logDescription)
        XCTAssertEqual(kCFErrorDomainCFNetwork as String, ErrorDomain.cfNetwork.logDescription)
        XCTAssertEqual(DCErrorDomain, ErrorDomain.deviceCheck.logDescription)
    }

    /// A domain is never echoed, so a name, a card number or a token in one is written `other`.
    func testAnyOtherDomainIsWrittenOther() {
        for domain in ["Jane Smith", "4111111111111111", "pyb_live_x", "", "NSURLErrorDomain ", "nsurlerrordomain", "other"] {
            let error = NSError(domain: domain, code: 7)

            XCTAssertEqual(ErrorDomain(of: error), .other, domain)
            XCTAssertEqual(PayabliLogMessage("\(ErrorDomain(of: error))(\(error.code))").rendered, "other(7)", domain)
        }
    }

    /// Every case's text is fixed: a sentinel domain is named `other`, and each case still writes its own literal.
    func testEachCaseWritesItsLiteral() {
        XCTAssertEqual(ErrorDomain(of: NSError(domain: "4111111111111111", code: 1)), .other)
        let table: [ErrorDomain: String] = [
            .url: "NSURLErrorDomain", .cocoa: "NSCocoaErrorDomain", .posix: "NSPOSIXErrorDomain",
            .osStatus: "NSOSStatusErrorDomain", .cfNetwork: "kCFErrorDomainCFNetwork",
            .deviceCheck: "com.apple.devicecheck.error", .tapToPay: "com.payabli.ttp", .payIn: "com.payabli.payIn",
            .session: "com.payabli.session", .cancellation: "Swift.CancellationError", .other: "other"
        ]

        XCTAssertEqual(Set(table.keys), Set(ErrorDomain.allCases))
        for domain in ErrorDomain.allCases {
            XCTAssertEqual(domain.logDescription, table[domain])
        }
    }
}
