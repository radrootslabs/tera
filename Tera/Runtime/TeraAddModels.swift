import Foundation

enum TeraAddCommandType: String, CaseIterable, Sendable, Equatable, Hashable, Identifiable {
  case createUpdate
  case createPhotoUpdate
  case createAsk
  case createEvent
  case createFoodAvailability

  var id: String {
    rawValue
  }

  var label: String {
    switch self {
    case .createUpdate: "Update"
    case .createPhotoUpdate: "Photo update"
    case .createAsk: "Ask"
    case .createEvent: "Event"
    case .createFoodAvailability: "Food availability"
    }
  }

  var todayCardType: TeraTodayCardType {
    switch self {
    case .createUpdate: .update
    case .createPhotoUpdate: .photoUpdate
    case .createAsk: .ask
    case .createEvent: .event
    case .createFoodAvailability: .foodAvailability
    }
  }
}

enum TeraAddFieldKind: Sendable, Equatable, Hashable {
  case text
  case multilineText
  case date
  case dateTime
  case decimal
  case choice
  case location
  case media
}

struct TeraAddField: Sendable, Equatable, Hashable, Identifiable {
  let schemaVersion: UInt16
  let id: String
  let label: String
  let kind: TeraAddFieldKind
  let required: Bool
  let choices: [String]
  let maxBytes: UInt64?
  let maxItems: UInt16?
}

struct TeraAddSchema: Sendable, Equatable, Hashable, Identifiable {
  let schemaVersion: UInt16
  let commandType: TeraAddCommandType
  let label: String
  let fields: [TeraAddField]

  var id: TeraAddCommandType {
    commandType
  }
}

enum TeraProductSurfaceContractError: LocalizedError, Sendable, Equatable {
  case invalidAddSchemaInventory

  var errorDescription: String? {
    "The Add product contract does not match this app."
  }
}

enum TeraProductSurfaceContract {
  private struct MediaProfile: Equatable {
    let required: Bool
    let maximum: UInt16
  }

  static let supportingSurfaceIDs = ["context_picker", "search", "me", "settings"]

  static var snapshot: String {
    let cards = TeraTodayCardType.allCases.map(\.rawValue).joined(separator: ",")
    let commands = TeraAddCommandType.allCases.map(\.rawValue).joined(separator: ",")
    let supporting = supportingSurfaceIDs.joined(separator: ",")
    return "today=\(cards)|add=\(commands)|support=\(supporting)"
  }

  static func validate(schemas: [TeraAddSchema]) throws -> [TeraAddSchema] {
    let expectedCommands = TeraAddCommandType.allCases
    guard schemas.map(\.commandType) == expectedCommands,
      schemas.allSatisfy({ $0.schemaVersion == 1 && $0.label == $0.commandType.label }),
      schemas.allSatisfy({ schema in
        schema.fields.allSatisfy { $0.schemaVersion == 1 }
          && Set(schema.fields.map(\.id)).count == schema.fields.count
      }),
      schemas.allSatisfy({ $0.fields.map(\.id) == expectedFieldIDs(for: $0.commandType) }),
      schemas.allSatisfy({ $0.fields.map(\.kind) == expectedFieldKinds(for: $0.commandType) }),
      schemas.allSatisfy({
        requiredFieldIDs(in: $0) == expectedRequiredFieldIDs(for: $0.commandType)
      }),
      schemas.allSatisfy({ mediaProfile(in: $0) == expectedMediaProfile(for: $0.commandType) }),
      schemas.first(where: { $0.commandType == .createFoodAvailability })?
        .fields.first(where: { $0.id == "unit" })?.choices
        == ["g", "kg", "lb", "oz", "each", "dozen", "bunch", "punnet", "bag", "basket"]
    else {
      throw TeraProductSurfaceContractError.invalidAddSchemaInventory
    }
    return schemas
  }

  private static func expectedFieldIDs(for command: TeraAddCommandType) -> [String] {
    switch command {
    case .createUpdate:
      ["content"]
    case .createPhotoUpdate, .createAsk:
      ["content", "media"]
    case .createEvent:
      ["identifier", "title", "content", "event_start", "event_end", "location", "media"]
    case .createFoodAvailability:
      [
        "identifier", "title", "summary", "content", "location", "price_amount", "currency",
        "unit", "quantity", "media",
      ]
    }
  }

  private static func expectedRequiredFieldIDs(for command: TeraAddCommandType) -> Set<String> {
    switch command {
    case .createUpdate:
      ["content"]
    case .createPhotoUpdate:
      ["content", "media"]
    case .createAsk:
      ["content"]
    case .createEvent:
      ["identifier", "title", "event_start"]
    case .createFoodAvailability:
      ["identifier", "title", "summary", "content", "location", "price_amount", "currency", "unit"]
    }
  }

  private static func expectedFieldKinds(
    for command: TeraAddCommandType
  ) -> [TeraAddFieldKind] {
    switch command {
    case .createUpdate:
      [.multilineText]
    case .createPhotoUpdate, .createAsk:
      [.multilineText, .media]
    case .createEvent:
      [.text, .text, .multilineText, .dateTime, .dateTime, .location, .media]
    case .createFoodAvailability:
      [
        .text, .text, .text, .multilineText, .location, .decimal, .choice, .choice, .decimal,
        .media,
      ]
    }
  }

  private static func requiredFieldIDs(in schema: TeraAddSchema) -> Set<String> {
    Set(schema.fields.lazy.filter(\.required).map(\.id))
  }

  private static func expectedMediaProfile(
    for command: TeraAddCommandType
  ) -> MediaProfile? {
    switch command {
    case .createUpdate:
      nil
    case .createPhotoUpdate:
      MediaProfile(required: true, maximum: 20)
    case .createAsk:
      MediaProfile(required: false, maximum: 20)
    case .createEvent:
      MediaProfile(required: false, maximum: 1)
    case .createFoodAvailability:
      MediaProfile(required: false, maximum: 20)
    }
  }

  private static func mediaProfile(
    in schema: TeraAddSchema
  ) -> MediaProfile? {
    let fields = schema.fields.filter { $0.kind == .media }
    guard fields.count == 1, let field = fields.first, let maximum = field.maxItems else {
      return nil
    }
    return MediaProfile(required: field.required, maximum: maximum)
  }
}

enum TeraEventTiming: String, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
  case allDay
  case timed

  var id: String {
    rawValue
  }

  var label: String {
    self == .allDay ? "All day" : "Specific time"
  }
}

struct TeraPreparedMedia: Sendable, Equatable, Hashable, Identifiable {
  let opaqueReference: String
  let remoteURL: String?
  let sha256: String
  let mediaType: String
  let byteSize: UInt64
  let width: UInt32
  let height: UInt32
  var alt: String
  let preparedAtUnixSeconds: UInt64

  var id: String {
    opaqueReference
  }
}

struct TeraAddForm: Sendable, Equatable, Hashable {
  var commandType: TeraAddCommandType
  var content: String = ""
  var identifier: String?
  var title: String?
  var summary: String?
  var location: String?
  var eventTiming: TeraEventTiming?
  var eventStartDate: String?
  var eventEndDate: String?
  var eventStartUnixSeconds: UInt64?
  var eventEndUnixSeconds: UInt64?
  var eventTimezone: String?
  var priceAmount: String?
  var currency: String?
  var unit: String?
  var quantity: String?
  var foodPublishedAtUnixSeconds: UInt64?
  var foodStatus: String?
  var media: [TeraPreparedMedia] = []

  static func empty(_ type: TeraAddCommandType = .createUpdate) -> Self {
    var form = Self(commandType: type)
    if type == .createEvent {
      form.eventTiming = .timed
      form.eventTimezone = TimeZone.current.identifier
    }
    return form
  }
}

struct TeraAddRuntimeInput: Sendable, Equatable {
  let form: TeraAddForm
  let media: [TeraPreparedMediaHandle]
}
