# frozen_string_literal: true

module SubmitterReminders
  # Starts a sweep every few minutes from a thread in the Sidekiq process.
  module Scheduler
    CHECK_INTERVAL = 1.minute
    SWEEP_INTERVAL = 10.minutes

    module_function

    def start
      Thread.new do
        loop do
          sleep CHECK_INTERVAL

          tick
        end
      end
    end

    def tick
      return unless SubmitterReminders.once('submitter_reminders:sweep', SWEEP_INTERVAL)

      ProcessSubmitterRemindersJob.perform_async
    rescue StandardError => e
      Rails.logger.error("Reminders: #{e.class} #{e.message}")
      Rollbar.error(e) if defined?(Rollbar)
    end
  end
end
