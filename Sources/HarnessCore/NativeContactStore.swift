import Contacts
import Foundation

struct MacContact: Equatable {
    var id: String?
    var names: [String: String] = [:]
    var phones: [[String: String]] = []
    var emails: [[String: String]] = []
    var addresses: [[String: String]] = []
    var birthday: DateComponents?

    static let nameKeys = ["given_name", "middle_name", "family_name", "prefix", "suffix", "nickname", "organization", "job_title"]
    static let addressKeys = ["street", "city", "state", "postal_code", "country", "country_code", "district", "county"]

    var name: String {
        [names["given_name"], names["middle_name"], names["family_name"]].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    var display: String {
        [name, names["organization"], emails.first?["value"], phones.first?["value"]].compactMap { $0 }.first { !$0.isEmpty } ?? id ?? ""
    }

    private var truncated: Bool {
        let lists = [phones, emails, addresses]
        if lists.contains(where: { $0.count > 20 }) { return true }
        let values = Array(names.values) + lists.flatMap { $0.flatMap { Array($0.values) } }
        return values.contains { $0.utf8.count > 512 }
    }

    var summary: [String: Any] {
        ["contact_id": id ?? "", "name": MacAppTools.bounded(display, 512), "organization": MacAppTools.bounded(names["organization"] ?? "", 512)]
    }

    var json: [String: Any] {
        var value: [String: Any] = names.mapValues { MacAppTools.bounded($0, 512) }
        func limited(_ rows: [[String: String]]) -> [[String: String]] {
            rows.prefix(20).map { $0.mapValues { MacAppTools.bounded($0, 512) } }
        }
        value["contact_id"] = id
        value["phones"] = limited(phones)
        value["emails"] = limited(emails)
        value["addresses"] = limited(addresses)
        value["truncated"] = truncated
        if let birthday, let month = birthday.month, let day = birthday.day {
            let year = birthday.year.map { String(format: "%04d", $0) } ?? "-"
            value["birthday"] = year + String(format: "-%02d-%02d", month, day)
        }
        return value
    }

    func matches(_ query: String) -> Bool {
        if ([name] + Array(names.values) + emails.compactMap { $0["value"] } + phones.compactMap { $0["value"] }).contains(where: { $0.localizedStandardContains(query) }) { return true }
        guard query.allSatisfy({ $0.isNumber || "+-(). ".contains($0) }) else { return false }
        let digits = query.filter(\.isNumber)
        return !digits.isEmpty && phones.contains { $0["value"]?.filter(\.isNumber).contains(digits) == true }
    }

    static func parseBirthday(_ value: String) throws -> DateComponents? {
        if value.isEmpty { return nil }
        let yearless = value.hasPrefix("--")
        let full = yearless ? "2000" + String(value.dropFirst()) : value
        let parts = full.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.count) == [4, 2, 2], let year = Int(parts[0]), (1...9999).contains(year),
              let month = Int(parts[1]), let day = Int(parts[2]),
              DateComponents(year: year, month: month, day: day).isValidDate(in: Calendar(identifier: .gregorian)) else { throw MacToolField.invalid("birthday") }
        return DateComponents(year: yearless ? nil : year, month: month, day: day)
    }
}

protocol MacContactStore: MacAppPermission {
    func search(_ query: String) throws -> [MacContact]
    func get(_ id: String) throws -> MacContact
    func groups() throws -> [(id: String, name: String)]
    func save(_ value: MacContact, replacing original: MacContact?) throws -> MacContact
    func delete(_ original: MacContact) throws
}

final class NativeContactStore: MacContactStore {
    private let queue = DispatchQueue(label: "Dictator.Contacts", qos: .userInitiated)
    private lazy var store = CNContactStore()
    private let searchKeys = [CNContactIdentifierKey, CNContactGivenNameKey, CNContactMiddleNameKey, CNContactFamilyNameKey, CNContactNamePrefixKey, CNContactNameSuffixKey, CNContactNicknameKey, CNContactOrganizationNameKey, CNContactJobTitleKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
    private var keys: [CNKeyDescriptor] { searchKeys + ([CNContactPostalAddressesKey, CNContactBirthdayKey] as [CNKeyDescriptor]) }

    var access: MacAppAccess {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: return .granted
        case .notDetermined: return .undetermined
        default: return .denied
        }
    }

    func requestAccess(_ completion: @escaping (Error?) -> Void) {
        queue.async { self.store.requestAccess(for: .contacts) { _, error in completion(error) } }
    }

    private func card(_ contact: CNContact) -> MacContact {
        let names = ["given_name": contact.givenName, "middle_name": contact.middleName, "family_name": contact.familyName, "prefix": contact.namePrefix, "suffix": contact.nameSuffix, "nickname": contact.nickname, "organization": contact.organizationName, "job_title": contact.jobTitle]
        let phones = contact.phoneNumbers.map { ["label": $0.label ?? "", "value": $0.value.stringValue] }
        let emails = contact.emailAddresses.map { ["label": $0.label ?? "", "value": $0.value as String] }
        var result = MacContact(id: contact.identifier, names: names, phones: phones, emails: emails)
        guard contact.isKeyAvailable(CNContactPostalAddressesKey) else { return result }
        result.birthday = contact.birthday
        result.addresses = contact.postalAddresses.map { item in
            let address = item.value
            return ["label": item.label ?? "", "street": address.street, "district": address.subLocality, "city": address.city, "county": address.subAdministrativeArea, "state": address.state, "postal_code": address.postalCode, "country": address.country, "country_code": address.isoCountryCode]
        }
        return result
    }

    func search(_ query: String) throws -> [MacContact] {
        try queue.sync {
            var matches: [MacContact] = []
            let request = CNContactFetchRequest(keysToFetch: searchKeys)
            try store.enumerateContacts(with: request) { contact, _ in
                let value = self.card(contact)
                if value.matches(query) { matches.append(value) }
            }
            return matches
        }
    }

    func get(_ id: String) throws -> MacContact {
        try queue.sync { card(try store.unifiedContact(withIdentifier: id, keysToFetch: keys)) }
    }

    func groups() throws -> [(id: String, name: String)] {
        try queue.sync { try store.groups(matching: nil).map { ($0.identifier, $0.name) } }
    }

    private func editable(_ original: MacContact) throws -> CNMutableContact {
        let contact = try store.unifiedContact(withIdentifier: original.id ?? "", keysToFetch: keys)
        guard card(contact) == original, let copy = contact.mutableCopy() as? CNMutableContact else { throw HarnessFailure(CoreL10n.message("macApp.changed")) }
        return copy
    }

    func save(_ value: MacContact, replacing original: MacContact?) throws -> MacContact {
        try queue.sync {
            let contact = try original.map(editable) ?? CNMutableContact()
            let names: [String: ReferenceWritableKeyPath<CNMutableContact, String>] = ["given_name": \.givenName, "middle_name": \.middleName, "family_name": \.familyName, "prefix": \.namePrefix, "suffix": \.nameSuffix, "nickname": \.nickname, "organization": \.organizationName, "job_title": \.jobTitle]
            for (key, path) in names where original?.names[key] != value.names[key] {
                contact[keyPath: path] = value.names[key] ?? ""
            }
            if value.phones != original?.phones {
                contact.phoneNumbers = value.phones.map { CNLabeledValue(label: $0["label"], value: CNPhoneNumber(stringValue: $0["value"] ?? "")) }
            }
            if value.emails != original?.emails {
                contact.emailAddresses = value.emails.map { CNLabeledValue(label: $0["label"], value: ($0["value"] ?? "") as NSString) }
            }
            if value.addresses != original?.addresses {
                contact.postalAddresses = value.addresses.map { item in
                    let address = CNMutablePostalAddress()
                    address.street = item["street"] ?? ""
                    address.subLocality = item["district"] ?? ""
                    address.city = item["city"] ?? ""
                    address.subAdministrativeArea = item["county"] ?? ""
                    address.state = item["state"] ?? ""
                    address.postalCode = item["postal_code"] ?? ""
                    address.country = item["country"] ?? ""
                    address.isoCountryCode = item["country_code"] ?? ""
                    return CNLabeledValue(label: item["label"], value: address)
                }
            }
            if original?.birthday != value.birthday { contact.birthday = value.birthday }
            let request = CNSaveRequest()
            if original == nil {
                request.add(contact, toContainerWithIdentifier: nil)
            } else {
                request.update(contact)
            }
            try store.execute(request)
            var saved = value
            saved.id = contact.identifier
            return saved
        }
    }

    func delete(_ original: MacContact) throws {
        try queue.sync {
            let request = CNSaveRequest()
            request.delete(try editable(original))
            try store.execute(request)
        }
    }
}
