import Foundation

/// The signed-in account, from `GET /api/user/info`.
public struct User: Codable, Equatable, Identifiable, Sendable {
    public var id: Int
    public var slug: String?
    public var nickname: String?
    public var email: String?
    public var picture: String
    public var isOnboarded: Bool
    public var isAdmin: Bool
    public var isCompany: Bool
    public var companyName: String
    public var inviteCode: String
    public var referralCode: String
    public var lastLoginType: String?
    public var stripeCustomerId: String?

    private enum CodingKeys: String, CodingKey {
        case id, slug, email, picture, nickname
        case isOnboarded = "is_onboarded"
        case isAdmin = "is_admin"
        case isCompany = "is_company"
        case companyName = "company_name"
        case inviteCode = "invite_code"
        case referralCode = "referral_code"
        case lastLoginType = "last_login_type"
        case stripeCustomerId = "stripe_customer_id"
    }

    public init(id: Int, slug: String? = nil, email: String? = nil, picture: String = "", isOnboarded: Bool = true,
                isAdmin: Bool = false, isCompany: Bool = false, companyName: String = "", inviteCode: String = "",
                referralCode: String = "", lastLoginType: String? = nil, stripeCustomerId: String? = nil, nickname: String? = nil) {
        self.id = id
        self.slug = slug
        self.nickname = nickname
        self.email = email
        self.picture = picture
        self.isOnboarded = isOnboarded
        self.isAdmin = isAdmin
        self.isCompany = isCompany
        self.companyName = companyName
        self.inviteCode = inviteCode
        self.referralCode = referralCode
        self.lastLoginType = lastLoginType
        self.stripeCustomerId = stripeCustomerId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(.id) ?? 0
        slug = c.lenientString(.slug)
        nickname = c.lenientString(.nickname)
        email = c.lenientString(.email)
        picture = c.lenientString(.picture) ?? ""
        isOnboarded = c.lenientBool(.isOnboarded) ?? false
        isAdmin = c.lenientBool(.isAdmin) ?? false
        isCompany = c.lenientBool(.isCompany) ?? false
        companyName = c.lenientString(.companyName) ?? ""
        inviteCode = c.lenientString(.inviteCode) ?? ""
        referralCode = c.lenientString(.referralCode) ?? ""
        lastLoginType = c.lenientString(.lastLoginType)
        stripeCustomerId = c.lenientString(.stripeCustomerId)
    }

    /// False when the account has not been attached to an invitation yet.
    public var hasReferralCode: Bool {
        let code = referralCode.trimmingCharacters(in: .whitespaces)
        return !code.isEmpty && code != "-"
    }

    /// The D1V profile name, falling back for accounts created before nicknames were available.
    public var profileName: String {
        if let nickname = nickname?.trimmingCharacters(in: .whitespacesAndNewlines), !nickname.isEmpty {
            return nickname
        }
        return displayName
    }

    /// Best available name for display.
    public var displayName: String {
        if let slug, !slug.isEmpty { return slug }
        if let email, !email.isEmpty { return email }
        return "#\(id)"
    }
}
