//
//  FeedbackFormView.swift
//  SwiftUIFeatureBugReport
//

import CloudKit
import SwiftUI

public struct FeedbackFormView: View {

    @Environment(\.dismiss) private var dismiss

    @State private var store: FeedbackStore

    @State private var type: FeedbackType
    @State private var title: String
    @State private var body_: String
    @State private var imageData: [Data]

    @State private var isSubmitting = false
    @State private var showSuccess = false
    @State private var error: FeedbackError?

    @State private var matches: [FeedbackRequest] = []
    @State private var lastSearchedText = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var votedFromSearch: FeedbackRequest?

    /// Defaults to on - the developer asked for this context, and it is only ever attached to a
    /// private, developer-only record. Off by choice, never by default.
    @State private var includeMetadata = true

    private let metadata: [String: String]
    private let embedsNavigationStack: Bool

    /// Fires at four characters or more, debounced. Below that the token search is all noise.
    private static let searchMinimumLength = 4
    private static let searchDebounce = Duration.milliseconds(450)

    public init(configuration: FeedbackConfiguration,
                prefill: FeedbackPrefill? = nil,
                embedsNavigationStack: Bool = true) {

        self.init(store: FeedbackStore(configuration: configuration),
                  prefill: prefill,
                  embedsNavigationStack: embedsNavigationStack)
    }

    public init(store: FeedbackStore,
                prefill: FeedbackPrefill? = nil,
                initialType: FeedbackType = .bug,
                embedsNavigationStack: Bool = true) {

        self.store = store
        self.metadata = prefill?.metadata ?? [:]
        self.embedsNavigationStack = embedsNavigationStack

        _type = State(initialValue: prefill?.type ?? initialType)
        _title = State(initialValue: prefill?.title ?? "")
        _body_ = State(initialValue: prefill?.body ?? "")
        _imageData = State(initialValue: Self.resolvedInitialImages(
            from: prefill?.imageData ?? [],
            allowImageAttachments: store.configuration.allowImageAttachments
        ))
    }

    nonisolated static func resolvedInitialImages(
        from imageData: [Data],
        allowImageAttachments: Bool
    ) -> [Data] {
        guard allowImageAttachments else { return [] }
        return Array(imageData.filter { !$0.isEmpty }.prefix(FeedbackRequest.maximumImages))
    }

    /// Title and body are both required. This stays required whatever a `FeedbackPrefill` supplied -
    /// prefilling is a convenience, not a way to submit an empty report.
    private var canSubmit: Bool {

        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !body_.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isSubmitting
            && store.canWrite
    }

    public var body: some View {

        if embedsNavigationStack {

            NavigationStack { form }
        }
        else {

            form
        }
    }

    @ViewBuilder private var form: some View {

        Form {

            if !store.canWrite && store.container.identityState != .resolving {

                Section { ReadOnlyNotice() }
            }

            Section {

                Picker(L10n.t("feedback.form.type"), selection: $type) {

                    Text(FeedbackType.bug.localised).tag(FeedbackType.bug)
                    Text(FeedbackType.feature.localised).tag(FeedbackType.feature)
                }
                .pickerStyle(.segmented)
                .accessibilityLabel(L10n.t("feedback.form.typeAccessibility"))
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .compactSectionSpacing()

            Section {

                TextField(L10n.t("feedback.common.title"), text: $title)
                    .onChange(of: title) { _, newValue in scheduleSearch(for: newValue) }

            } header: { Text(L10n.t("feedback.common.title")) }

            if !matches.isEmpty { searchResults }

            Section {

                FeedbackTextEditor(placeholder: L10n.t("feedback.form.bodyPlaceholder"),
                                   text: $body_)

            } header: { Text(L10n.t("feedback.common.details")) }

            if store.configuration.allowImageAttachments {

                Section { ImageAttachmentPicker(imageData: $imageData) }
            }

            Section {

                NavigationLink {

                    MetadataDisclosureView(includeMetadata: $includeMetadata, environment: DeviceInfo.current(), metadata: metadata)

                } label: { Label(L10n.t("feedback.form.metadataLink"), systemImage: "info.circle") }
            }

#if !os(macOS)
            Section {

                Button(action: { submit() }) {

                    HStack {

                        Text(L10n.t("feedback.common.submit"))

                        if isSubmitting {

                            Spacer()

                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(!canSubmit)
            }
#endif

            if let error {

                Section { FeedbackErrorBanner(error: error, retry: nil) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(L10n.t("feedback.board.newFeedback"))
        .inlineNavigationTitle()
        .toolbar {

            ToolbarItem(placement: toolbarLeadingPlacement) {

                // 图标按钮，文字仍作为无障碍标签保留
                Button(role: .cancel, action: { dismiss() }) {

                    Label(L10n.t("feedback.common.cancel"), systemImage: "xmark")
                        .labelStyle(.iconOnly)
                }
            }

#if os(macOS)
            // Native sheet convention: primary action bottom-right, not a full-width row inside the form.
            ToolbarItem(placement: .confirmationAction) {

                Button(action: { submit() }) {

                    if isSubmitting {

                        ProgressView().controlSize(.small)
                    }
                    else {

                        Label(L10n.t("feedback.common.submit"), systemImage: "paperplane")
                            .labelStyle(.iconOnly)
                    }
                }
                .disabled(!canSubmit)
                .help(L10n.t("feedback.common.submit"))
            }
#endif
        }
        .onDisappear { searchTask?.cancel() }
        .task { await store.start() }

        .alert(L10n.t("feedback.form.thanks"), isPresented: $showSuccess) {

            Button(L10n.t("feedback.common.ok")) { dismiss() }

        } message: { Text(L10n.t("feedback.form.submittedMessage")) }

        .alert(L10n.t("feedback.form.votedTitle"), isPresented: .constant(votedFromSearch != nil)) {

            Button(L10n.t("feedback.common.ok")) {

                votedFromSearch = nil
                dismiss()
            }

        } message: {

            Text(L10n.t("feedback.form.votedMessage \(votedFromSearch?.title ?? "")"))
        }
    }

    // MARK: - Search before submit

    /// **Never blocks submission.** Titles overlap innocently, and blocking on a near-match would lose
    /// real reports. This is a nudge with a vote button attached, nothing more.
    @ViewBuilder private var searchResults: some View {

        Section {

            ForEach(matches) { match in

                HStack(alignment: .firstTextBaseline) {

                    VStack(alignment: .leading, spacing: 4) {

                        Text(match.title)
                            .font(.subheadline)
                            .lineLimit(2)

                        // "Fixed in 2.1" is the single most useful thing to tell someone who is about
                        // to file a duplicate, so completed requests are included and flagged.
                        if match.status == .complete {

                            ResolvedVersionBadge(version: match.resolvedInVersion)
                        }
                        else if match.status != .open {

                            StatusBadge(status: match.status)
                        }
                    }

                    Spacer(minLength: 8)

                    VoteButton(count: store.votes.tally(for: match.id),
                               hasVoted: store.votes.hasVoted(on: match.id),
                               isBusy: false,
                               isEnabled: store.canWrite,
                               action: { voteFromSearch(match) })
                }
            }

        } header: { Text(L10n.t("feedback.form.duplicatesHeader")) }
          footer: { Text(L10n.t("feedback.form.duplicatesFooter")) }
    }

    private func scheduleSearch(for text: String) {

        searchTask?.cancel()

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard trimmed.count >= Self.searchMinimumLength else {

            matches = []
            lastSearchedText = ""

            return
        }

        // Skip if the text has not actually changed since the last search.
        guard trimmed != lastSearchedText else { return }

        searchTask = Task {

            try? await Task.sleep(for: Self.searchDebounce)

            guard !Task.isCancelled else { return }

            let results = await store.requests.search(trimmed)

            guard !Task.isCancelled else { return }

            lastSearchedText = trimmed
            matches = results
        }
    }

    private func voteFromSearch(_ match: FeedbackRequest) {

        Task {

            do {

                try await store.votes.vote(on: match.id)

                votedFromSearch = match
            }
            catch {

                self.error = CloudKitErrorHandler.classify(error)
            }
        }
    }

    // MARK: - Submit

    private func submit() {

        // The button is disabled while a save is in flight. That is the whole of the double-tap
        // defence, and it is the only submission throttle here - a client-side cooldown is bypassable
        // and so protects nothing.
        guard canSubmit else { return }

        isSubmitting = true
        error = nil

        Task {

            do {

                _ = try await store.submit(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                           body: body_.trimmingCharacters(in: .whitespacesAndNewlines),
                                           type: type,
                                           imageData: imageData,
                                           metadata: includeMetadata ? metadata : [:])

                showSuccess = true
            }
            catch {

                self.error = error as? FeedbackError ?? CloudKitErrorHandler.classify(error)
            }

            isSubmitting = false
        }
    }
}
