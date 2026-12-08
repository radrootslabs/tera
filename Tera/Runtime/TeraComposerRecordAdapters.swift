import Foundation
import TeraKitBindings

extension TeraComposerScope {
  var generatedValue: FfiComposerScopeRecord {
    FfiComposerScopeRecord(schemaVersion: 1, authorPublicKey: authorPublicKey, localNetworkId: localNetworkID)
  }
}

extension FfiComposerScopeRecord {
  var composerAppValue: TeraComposerScope {
    get throws {
      try TeraGeneratedComposer.version(schemaVersion)
      return TeraComposerScope(authorPublicKey: authorPublicKey, localNetworkID: localNetworkId)
    }
  }
}

extension TeraComposerSaveRequest {
  var generatedValue: FfiComposerSaveRequest {
    FfiComposerSaveRequest(schemaVersion: 1, scope: scope.generatedValue, id: id,
                           expectedRevision: expectedRevision, editSequence: editSequence, form: form.generatedValue)
  }
}

extension FfiComposerDraftRecord {
  var composerAppValue: TeraComposerDraft {
    get throws {
      try TeraGeneratedComposer.version(schemaVersion)
      return try TeraComposerDraft(scope: scope.composerAppValue, id: id, revision: revision,
                                   editSequence: editSequence, form: form.composerAppValue)
    }
  }
}

extension TeraComposerForm {
  var generatedValue: FfiComposerFormRecord {
    FfiComposerFormRecord(
      schemaVersion: 1,
      commandType: commandType.composerGeneratedValue,
      content: content,
      identifier: identifier,
      title: title,
      summary: summary,
      location: location,
      eventTiming: eventTiming?.composerGeneratedValue,
      eventStartDate: eventStartDate,
      eventEndDate: eventEndDate,
      eventStartUnixS: eventStartUnixSeconds,
      eventEndUnixS: eventEndUnixSeconds,
      eventTimezone: eventTimezone,
      priceAmount: priceAmount,
      currency: currency,
      unit: unit,
      quantity: quantity,
      foodPublishedAtUnixS: foodPublishedAtUnixSeconds,
      foodStatus: foodStatus,
      media: media.map(\.generatedValue)
    )
  }
}

extension FfiComposerFormRecord {
  var composerAppValue: TeraComposerForm {
    get throws {
      try TeraGeneratedComposer.version(schemaVersion)
      var form = TeraComposerForm(commandType: commandType.composerAppValue)
      form.content = content
      form.identifier = identifier
      form.title = title
      form.summary = summary
      form.location = location
      form.eventTiming = eventTiming?.composerAppValue
      form.eventStartDate = eventStartDate
      form.eventEndDate = eventEndDate
      form.eventStartUnixSeconds = eventStartUnixS
      form.eventEndUnixSeconds = eventEndUnixS
      form.eventTimezone = eventTimezone
      form.priceAmount = priceAmount
      form.currency = currency
      form.unit = unit
      form.quantity = quantity
      form.foodPublishedAtUnixSeconds = foodPublishedAtUnixS
      form.foodStatus = foodStatus
      form.media = try media.map { try $0.composerAppValue }
      return form
    }
  }
}

extension TeraComposerMedia {
  var generatedValue: FfiComposerMediaRecord {
    FfiComposerMediaRecord(
      schemaVersion: 1,
      opaqueReference: opaqueReference,
      sha256: sha256,
      mediaType: mediaType,
      byteSize: byteSize,
      width: width,
      height: height,
      alt: alt,
      preparedAtUnixS: preparedAtUnixSeconds
    )
  }
}

extension FfiComposerMediaRecord {
  var composerAppValue: TeraComposerMedia {
    get throws {
      try TeraGeneratedComposer.version(schemaVersion)
      return TeraComposerMedia(
        opaqueReference: opaqueReference,
        sha256: sha256,
        mediaType: mediaType,
        byteSize: byteSize,
        width: width,
        height: height,
        alt: alt,
        preparedAtUnixSeconds: preparedAtUnixS
      )
    }
  }
}

extension TeraAddCommandType {
  fileprivate var composerGeneratedValue: FfiAddCommandType {
    switch self {
    case .createUpdate: .createUpdate
    case .createPhotoUpdate: .createPhotoUpdate
    case .createAsk: .createAsk
    case .createEvent: .createEvent
    case .createFoodAvailability: .createFoodAvailability
    }
  }
}

extension FfiAddCommandType {
  var composerAppValue: TeraAddCommandType {
    switch self {
    case .createUpdate: .createUpdate
    case .createPhotoUpdate: .createPhotoUpdate
    case .createAsk: .createAsk
    case .createEvent: .createEvent
    case .createFoodAvailability: .createFoodAvailability
    }
  }
}

extension TeraEventTiming {
  fileprivate var composerGeneratedValue: FfiEventTimingKind {
    switch self {
    case .allDay: .allDay
    case .timed: .timed
    }
  }
}

extension FfiEventTimingKind {
  fileprivate var composerAppValue: TeraEventTiming {
    switch self {
    case .allDay: .allDay
    case .timed: .timed
    }
  }
}
