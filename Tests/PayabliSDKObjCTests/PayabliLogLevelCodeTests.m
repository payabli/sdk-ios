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

/// Compiles against the selector and each named value; the levels they set are checked in Swift.
- (void)testTheSetterTakesTheNamedValues {
    [PayabliSessionObjC setLogLevel:PayabliLogLevelCodeDebug];
    [PayabliSessionObjC setLogLevel:PayabliLogLevelCodeNone];
}

/// A cast compiles, so a number no case names reaches the SDK. Here it must not stop the process; the level it
/// sets is checked in Swift.
- (void)testANumberThatNamesNoLevelDoesNotStopTheProcess {
    [PayabliSessionObjC setLogLevel:(PayabliLogLevelCode)9];
    [PayabliSessionObjC setLogLevel:(PayabliLogLevelCode)-1];
    [PayabliSessionObjC setLogLevel:PayabliLogLevelCodeNone];
}

@end
