# frozen_string_literal: true

class ProcessSubmitterRemindersJob
  include Sidekiq::Job

  sidekiq_options queue: :recurrent, retry: false

  def perform
    SubmitterReminders.enqueue_due
  end
end
