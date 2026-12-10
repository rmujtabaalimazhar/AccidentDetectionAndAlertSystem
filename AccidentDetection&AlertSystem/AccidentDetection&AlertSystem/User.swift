
import Foundation

/// Represents a registered User (driver, admin, or guardian) in the system.
struct User: Codable {
    var uid: String
    var name: String
    var password: String
    var role: String
    var contactNo: String
    
    enum CodingKeys: String, CodingKey {
        case uid = "Uid"
        case name = "Name"
        case password = "Password"
        case role = "Role"
        case contactNo = "Contact_No"
    }
}

/// Represents a Family Member / Guardian contact linked to a user for emergency alerts.
struct FamilyMemberRecord: Identifiable, Decodable {
    var id: Int { family_Id }
    let family_Id: Int
    let uid: String
    let guardian_Id: String
    let relationship: String
    let guardianName: String
    let guardianContact: String
}

