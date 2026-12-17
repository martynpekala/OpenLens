import SwiftUI

/// A single-choice agent question: each option answers with one tap, and
/// "Other…" opens a text field when the question accepts a custom answer.
/// Question and option text use the chat's Markdown renderer and text size.
struct OneTapChoiceQuestionView: View {
    let form: OCFormRequest
    let field: OCFormField
    let isSubmitting: Bool
    /// The server's reason for rejecting the last answer.
    let submissionError: String?
    let onAnswer: ([String: OCFormValue]) -> Void

    @State private var isTypingCustomAnswer = false
    @State private var customAnswer = ""
    @State private var submittingOptionValue: String?
    @FocusState private var isCustomAnswerFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                DeferredMarkdownTextView(text: form.title, foregroundColor: Color(.label), usesRetroTypography: false)
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if let title = field.title?.nilIfBlank, title != form.title {
                    DeferredMarkdownTextView(text: title, foregroundColor: Color(.label), usesRetroTypography: false)
                }
                if let description = field.description?.nilIfBlank {
                    DeferredMarkdownTextView(text: description, foregroundColor: .secondary, usesRetroTypography: false)
                }
            }

            VStack(spacing: 10) {
                ForEach(field.options) { option in
                    optionButton(option)
                }
                if field.custom {
                    customAnswerSection
                }
            }

            if let submissionError {
                FormSubmissionErrorLabel(message: submissionError)
            }
        }
    }

    private func optionButton(_ option: OCFormOption) -> some View {
        Button {
            submittingOptionValue = option.value
            answer(option.value)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    DeferredMarkdownTextView(text: option.label, foregroundColor: Color(.label), usesRetroTypography: false)
                    if let description = option.description?.nilIfBlank {
                        DeferredMarkdownTextView(text: description, foregroundColor: .secondary, usesRetroTypography: false)
                            .font(.subheadline)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if isSubmitting && submittingOptionValue == option.value {
                    ProgressView()
                } else {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.appUserAccent)
                        .accessibilityHidden(true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(isSubmitting)
        .accessibilityLabel(option.label)
        .accessibilityHint(AppText.formOneTapHint)
        .accessibilityIdentifier("form-option-\(option.value)")
    }

    @ViewBuilder
    private var customAnswerSection: some View {
        if isTypingCustomAnswer {
            HStack(spacing: 10) {
                TextField(field.placeholder ?? AppText.formCustomAnswerPlaceholder, text: $customAnswer, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($isCustomAnswerFocused)
                    .submitLabel(.send)
                    .onSubmit(sendCustomAnswer)
                    .accessibilityIdentifier("form-custom-answer")
                Button(AppText.formSendCustomAnswer, action: sendCustomAnswer)
                    .buttonStyle(.borderedProminent)
                    .tint(Color.appUserAccent)
                    .disabled(isSubmitting || customAnswerReply == nil)
            }
            .padding(12)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 14))
        } else {
            Button {
                isTypingCustomAnswer = true
                isCustomAnswerFocused = true
            } label: {
                Label(AppText.formOtherAnswer, systemImage: "square.and.pencil")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .disabled(isSubmitting)
            .accessibilityIdentifier("form-other-answer")
        }
    }

    private var customAnswerReply: [String: OCFormValue]? {
        InteractiveFormSafety.oneTapAnswer(customAnswer, for: field, in: form)
    }

    private func sendCustomAnswer() {
        guard let reply = customAnswerReply, !isSubmitting else { return }
        submittingOptionValue = nil
        onAnswer(reply)
    }

    private func answer(_ value: String) {
        guard !isSubmitting, let reply = InteractiveFormSafety.oneTapAnswer(value, for: field, in: form) else { return }
        onAnswer(reply)
    }
}

/// The server's reason for rejecting a form answer.
struct FormSubmissionErrorLabel: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.subheadline)
            .foregroundStyle(Color.appWarning)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("form-submission-error")
    }
}
