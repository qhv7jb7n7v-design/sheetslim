import XLCore

/// What ends the batch instead of one workbook: sixty equal errors tell no more than one.
enum BatchStop {
    static func isFatal(_ error: ExecutionError) -> Bool {
        switch error {
        // of the folder and its disk; an `io` of the source is `.unreadable` by then (see `BatchBookWorker.write`)
        case .diskFull, .io, .replacementDirectoryUnavailable: true
        case .blocked, .confirmationMissing, .plan, .targetIsSource, .targetExists, .targetNotRegularFile,
            .sourceChanged, .validationFailed, .semanticsChanged, .cancelled, .sourceNotWritable, .partNotInSource,
            .sourcePartUnreadable, .unwritable, .nothingToGain, .rewriteLengthChanged, .rewriteFailed, .auditFailed:
            false
        }
    }
}
