import Foundation
import PayabliSDKCore

/// The card-not-present routes as templates. A log names a request by its template; `captureAuthorized`, `void`
/// and `read` embed a transaction identifier, so their resolved paths are sent and never logged.
enum PayInRoutes {
    static let storeMethod: RouteTemplate = "/api/TokenStorage/add"
    static let capture: RouteTemplate = "/api/v2/MoneyIn/getpaid"
    static let authorize: RouteTemplate = "/api/v2/MoneyIn/authorize"
    static let captureAuthorized: RouteTemplate = "/api/v2/MoneyIn/capture/{transId}"
    static let void: RouteTemplate = "/api/v2/MoneyIn/void/{transId}"
    static let read: RouteTemplate = "/api/MoneyIn/details/{transId}"
}
