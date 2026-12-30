# frozen_string_literal: true

module SubmitterReminderEmail
  def invitation_reminder_email(submitter)
    key = AccountConfig::SUBMITTER_INVITATION_REMINDER_EMAIL_KEY

    @current_account = submitter.account
    @submitter = submitter

    assign_message_metadata('submitter_invitation_reminder', submitter)

    email_config = AccountConfigs.find_for_account(@current_account, key)

    I18n.with_locale(@current_account.locale) do
      default_text = AccountConfig::DEFAULT_VALUES[key].call

      @body = fetch_config_email_body(email_config) || default_text['body']
      subject = email_config&.value&.dig('subject').presence || default_text['subject']

      mail(to: submitter.friendly_name,
           from: from_address_for_submitter(submitter),
           subject: ReplaceEmailVariables.call(subject, submitter:),
           reply_to: build_submitter_reply_to(submitter, email_config:))
    end
  end
end
