# frozen_string_literal: true

Sidekiq.configure_server do |config|
  config.on(:startup) { SubmitterReminders::Scheduler.start }
end
