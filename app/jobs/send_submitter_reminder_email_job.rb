# frozen_string_literal: true

class SendSubmitterReminderEmailJob
  include Sidekiq::Job

  sidekiq_options queue: :mailers, retry: 8

  def perform(params = {})
    submitter = Submitter.find_by(id: params['submitter_id'])

    return unless submitter
    return unless (event = SubmitterReminders.claim(submitter))

    begin
      SubmitterMailer.invitation_reminder_email(submitter).deliver_now!
    rescue StandardError
      event.destroy!

      raise
    end
  end
end
