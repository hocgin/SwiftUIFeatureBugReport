//
//  FeedbackPrefillTests.swift
//  SwiftUIFeatureBugReportTests
//

import Foundation
import Testing
@testable import SwiftUIFeatureBugReport

@Suite("FeedbackPrefill Tests")
struct FeedbackPrefillTests {

    @Test("Default prefill has empty imageData")
    func defaultPrefillImageDataIsEmpty() {
        let prefill = FeedbackPrefill()
        #expect(prefill.imageData.isEmpty)
    }

    @Test("Initial images respect allowImageAttachments, non-empty filter, and maximumImages")
    func resolvedInitialImagesConstraints() {
        let img1 = Data([0x01])
        let img2 = Data([0x02])
        let img3 = Data([0x03])
        let img4 = Data([0x04])

        let allowed = FeedbackFormView.resolvedInitialImages(
            from: [Data(), img1, img2, img3, img4],
            allowImageAttachments: true
        )
        #expect(allowed == [img1, img2, img3])

        let disallowed = FeedbackFormView.resolvedInitialImages(
            from: [img1, img2],
            allowImageAttachments: false
        )
        #expect(disallowed.isEmpty)
    }
}
