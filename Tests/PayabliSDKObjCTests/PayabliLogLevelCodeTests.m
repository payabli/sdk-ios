@import XCTest;
@import PayabliSDKCore;

/// What an Objective-C host compiles against to set the SDK's log level: named values, whose numbers are fixed.
@interface PayabliLogLevelCodeTests : XCTestCase
@end

@implementation PayabliLogLevelCodeTests

- (void)testTheLogLevelValuesKeepTheirNumbers {
    XCTAssertEqual(PayabliLogLevelCodeNone, 0);
    XCTAssertEqual(PayabliLogLevelCodeDebug, 1);
    XCTAssertEqual(PayabliLogLevelCodeInfo, 2);
    XCTAssertEqual(PayabliLogLevelCodeWarn, 3);
    XCTAssertEqual(PayabliLogLevelCodeError, 4);
    XCTAssertEqual(PayabliLogLevelCodeFault, 5);
}

/// Compiles against the selector and each named value.
- (void)testTheSetterTakesTheNamedValues {
    [PayabliSessionObjC setLogLevel:PayabliLogLevelCodeDebug];
    [PayabliSessionObjC setLogLevel:PayabliLogLevelCodeNone];
}

@end
