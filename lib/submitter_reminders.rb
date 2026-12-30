# frozen_string_literal: true

# Reminds recipients who were emailed a signing request and haven't completed it.
#
# Each configured duration is counted from the last invitation email, so re-sending the
# invitation or delegating the document starts the schedule again. Nothing is scheduled per
# document: a regular sweep works out what is due, so changed settings apply immediately
# and reminders survive a restart.
module SubmitterReminders
  DURATION_KEYS = %w[first_duration second_duration third_duration].freeze

  # Reminders missed for longer than this, for example while the server was down, are skipped.
  CATCH_UP_PERIOD = 24.hours

  module_function

  def enqueue_due
    AccountConfig.where(key: AccountConfig::SUBMITTER_REMINDERS)
                 .where(account_id: Account.active.select(:id)).find_each do |config|
      next unless Accounts.can_send_emails?(config.account)

      load_candidates(config).find_each do |submitter|
        due_at = find_due_at(submitter, config)

        next unless due_at
        next unless once("submitter_reminders:#{submitter.id}:#{due_at.to_i}", CATCH_UP_PERIOD)

        SendSubmitterReminderEmailJob.perform_async('submitter_id' => submitter.id)
      end
    end
  end

  # Records the reminder before it is sent. The row lock and the event make a second attempt a no-op.
  def claim(submitter)
    config = AccountConfig.find_by(account_id: submitter.account_id, key: AccountConfig::SUBMITTER_REMINDERS)

    return unless config

    submitter.with_lock do
      SubmissionEvent.create!(submitter:, event_type: 'send_reminder_email') if find_due_at(submitter, config)
    end
  end

  def find_due_at(submitter, config)
    return unless remindable?(submitter)

    events = submitter.submission_events.where(event_type: %w[send_email send_reminder_email])
                      .pluck(:event_type, :event_timestamp)
    invited_at, reminded_at = %w[send_email send_reminder_email].map do |type|
      events.filter_map { |event_type, timestamp| timestamp if event_type == type }.max
    end

    return if invited_at.nil?
    return if submitter.submitter_versions.exists?(created_at: invited_at..)

    # A reminder that was already due when the settings were saved is not sent retroactively.
    earliest_at = [config.updated_at, CATCH_UP_PERIOD.ago].max

    due_at = load_durations(config).map { |duration| invited_at + duration }.grep(earliest_at..Time.current).max

    due_at if due_at && (reminded_at.nil? || reminded_at < due_at)
  end

  def remindable?(submitter)
    submission = submitter.submission

    return false if submitter.completed_at? || submitter.viewer? || submitter.email.to_s.exclude?('@')
    return false if submitter.preferences['send_email'] == false
    return false if submission.completed_at? || submission.archived_at? || submission.expired?
    return false if submission.template&.archived_at?
    return false if submission.submitters.any?(&:declined_at?)

    !ordered?(submission) || Submitters.current_submitter_order?(submitter)
  end

  def ordered?(submission)
    submission.submitters_order_preserved? || submission.template_submitters.to_a.any? { |item| item['order'] }
  end

  def load_candidates(config)
    durations = load_durations(config)

    return Submitter.none if durations.blank?

    invited_at = (CATCH_UP_PERIOD.ago - durations.max)..durations.min.ago

    Submitter.where(account_id: config.account_id, completed_at: nil, declined_at: nil)
             .where(id: SubmissionEvent.where(account_id: config.account_id, event_type: 'send_email',
                                              event_timestamp: invited_at).select(:submitter_id))
             .where(submission_id: Submission.active.pending.where(account_id: config.account_id).select(:id))
             .preload(submission: %i[submitters template])
  end

  def load_durations(config)
    AccountConfigs::REMINDER_DURATIONS.values_at(*config.value.to_h.values_at(*DURATION_KEYS)).compact.map do |value|
      amount, unit = value.split

      amount.to_i.public_send(unit)
    end
  end

  # Shared by all server processes through Redis: true only for the first caller within the period.
  def once(key, period)
    Sidekiq.redis { |conn| conn.call('SET', key, '1', 'NX', 'EX', period.to_i) } == 'OK'
  end
end
