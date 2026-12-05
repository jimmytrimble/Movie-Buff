import Vapor

struct ReportUserRequest: Content {
    let reason: String
}
