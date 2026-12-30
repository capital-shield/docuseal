# frozen_string_literal: true

describe SubmitterReminders do
  let(:account) { create(:account) }
  let(:author) { create(:user, account:) }
  let(:submitter_count) { 1 }
  let(:template) { create(:template, account:, author:, submitter_count:) }
  let(:submission) { create(:submission, :with_submitters, template:, created_by_user: author) }
  let(:submitter) { submission.submitters.min_by(&:id) }
  let(:start) { Time.zone.local(2026, 3, 2, 9) }
  let(:durations) { { 'first_duration' => 'two_days', 'second_duration' => 'five_days', 'third_duration' => '' } }
  let(:claimed) { Set.new }

  before do
    allow(described_class).to receive(:once) { |key, _| claimed.add?(key).present? }
    allow(Accounts).to receive(:can_send_emails?).and_return(true)
    ActionMailer::Base.deliveries.clear

    travel_to(start - 1.day) { create(:account_config, account:, key: 'submitter_reminders', value: durations) }
    invite(submitter)
  end

  def invite(submitter, at: start)
    create(:submission_event, submission: submitter.submission, submitter:, event_type: 'send_email',
                              event_timestamp: at)
    submitter.update!(sent_at: submitter.sent_at || at)
  end

  def recipients(at:)
    ActionMailer::Base.deliveries.clear

    travel_to(at) do
      ProcessSubmitterRemindersJob.new.perform
      SendSubmitterReminderEmailJob.drain
    end

    ActionMailer::Base.deliveries.flat_map(&:to)
  end

  it 'sends each reminder once when it is due and records it' do
    expect(recipients(at: start + 47.hours)).to be_empty
    expect(recipients(at: start + 48.hours + 5.minutes)).to eq([submitter.email])
    expect(recipients(at: start + 48.hours + 15.minutes)).to be_empty
    expect(recipients(at: start + 4.days)).to be_empty
    expect(recipients(at: start + 5.days + 5.minutes)).to eq([submitter.email])
    expect(recipients(at: start + 5.days + 20.minutes)).to be_empty
    expect(recipients(at: start + 30.days)).to be_empty

    expect(submitter.submission_events.send_reminder_email.count).to eq(2)
  end

  it 'does nothing without the setting' do
    AccountConfig.delete_all

    expect(recipients(at: start + 49.hours)).to be_empty
  end

  it 'does nothing when every duration is none' do
    AccountConfig.last.update_columns(value: durations.transform_values { '' })

    expect(recipients(at: start + 49.hours)).to be_empty
  end

  it 'does nothing when email is not configured' do
    allow(Accounts).to receive(:can_send_emails?).and_return(false)

    expect(recipients(at: start + 49.hours)).to be_empty
  end

  it 'does not send reminders that were already due when the setting was saved' do
    AccountConfig.last.update_columns(updated_at: start + 48.hours + 30.minutes)

    expect(recipients(at: start + 49.hours)).to be_empty
    expect(recipients(at: start + 5.days + 5.minutes)).to eq([submitter.email])
  end

  it 'catches up after a short outage but not a long one' do
    expect(recipients(at: start + 48.hours + 23.hours)).to eq([submitter.email])

    submitter.submission_events.send_reminder_email.delete_all
    claimed.clear

    expect(recipients(at: start + 48.hours + 25.hours)).to be_empty
  end

  {
    'completed' => ->(s) { s.update!(completed_at: Time.current) },
    'declined' => ->(s) { s.update!(declined_at: Time.current) },
    'opted out of email' => ->(s) { s.update!(preferences: { 'send_email' => false }) },
    'without an email' => ->(s) { s.update!(email: nil) },
    'archived' => ->(s) { s.submission.update!(archived_at: Time.current) },
    'expired' => ->(s) { s.submission.update!(expire_at: Time.zone.local(2026, 3, 3)) },
    'from an archived template' => ->(s) { s.template.update!(archived_at: Time.current) },
    'never emailed' => ->(s) { s.submission_events.delete_all }
  }.each do |state, change|
    it "does not remind a recipient that is #{state}" do
      change.call(submitter)

      expect(recipients(at: start + 49.hours)).to be_empty
    end
  end

  it 'does not remind a recipient who signed after the reminder was queued' do
    travel_to(start + 49.hours) do
      described_class.enqueue_due
      submitter.update!(completed_at: Time.current)
      SendSubmitterReminderEmailJob.drain
    end

    expect(ActionMailer::Base.deliveries).to be_empty
  end

  it 'counts from the latest invitation' do
    invite(submitter, at: start + 1.day)

    expect(recipients(at: start + 49.hours)).to be_empty
    expect(recipients(at: start + 73.hours)).to eq([submitter.email])
  end

  it 'does not remind a changed address that has not been invited' do
    travel_to(start + 1.day) { submitter.submitter_versions.create!(slug: submitter.slug, email: submitter.email) }
    submitter.update!(email: 'new@example.com', slug: 'new-slug')

    expect(recipients(at: start + 49.hours)).to be_empty

    invite(submitter, at: start + 3.days)

    expect(recipients(at: start + 5.days + 5.minutes)).to eq(['new@example.com'])
  end

  it 'sends one email when the job runs twice' do
    travel_to(start + 49.hours) do
      2.times { SendSubmitterReminderEmailJob.new.perform('submitter_id' => submitter.id) }
    end

    expect(ActionMailer::Base.deliveries.size).to eq(1)
  end

  it 'leaves no record and can be retried when sending fails' do
    mail = instance_double(ActionMailer::MessageDelivery)
    allow(mail).to receive(:deliver_now!).and_raise(Net::OpenTimeout)
    allow(SubmitterMailer).to receive(:invitation_reminder_email).and_return(mail)

    travel_to(start + 49.hours) do
      job = SendSubmitterReminderEmailJob.new

      expect { job.perform('submitter_id' => submitter.id) }.to raise_error(Net::OpenTimeout)
      expect(submitter.submission_events.send_reminder_email).to be_empty

      allow(SubmitterMailer).to receive(:invitation_reminder_email).and_call_original
      job.perform('submitter_id' => submitter.id)
    end

    expect(ActionMailer::Base.deliveries.size).to eq(1)
  end

  it 'ignores a deleted recipient' do
    expect { SendSubmitterReminderEmailJob.new.perform('submitter_id' => 0) }.not_to raise_error
  end

  context 'with two signers' do
    let(:submitter_count) { 2 }
    let(:second) { submission.submitters.max_by(&:id) }

    before { invite(second) }

    it 'reminds both when there is no signing order' do
      expect(recipients(at: start + 49.hours)).to contain_exactly(submitter.email, second.email)
    end

    it 'reminds only the one whose turn it is' do
      submission.update!(submitters_order: 'preserved')

      expect(recipients(at: start + 49.hours)).to eq([submitter.email])

      submitter.update!(completed_at: start + 3.days)

      expect(recipients(at: start + 5.days + 5.minutes)).to eq([second.email])
    end

    it 'reminds nobody once one of them declined' do
      submitter.update!(declined_at: start + 1.hour)

      expect(recipients(at: start + 49.hours)).to be_empty
    end

    it 'does not remind people who only receive a copy to view' do
      submission.update!(template_submitters: submission.template_submitters.map do |item|
        item['uuid'] == second.uuid ? item.merge('is_viewer' => true) : item
      end)

      expect(recipients(at: start + 49.hours)).to eq([submitter.email])
    end
  end

  describe 'the email' do
    def remind
      recipients(at: start + 49.hours)

      ActionMailer::Base.deliveries.last
    end

    it 'has its own default text' do
      mail = remind

      expect(mail.subject).to eq(%(Reminder: "#{template.name}" is waiting for your signature))
      expect(mail.html_part.decoded).to include('friendly reminder', "/s/#{submitter.slug}", account.name)
      expect(mail.html_part.decoded).not_to match(/invited|\{/)
      expect(mail.reply_to).to eq([author.email])
    end

    it 'has a default text in every account language' do
      texts = %w[en es it fr pt de nl].map do |locale|
        I18n.with_locale(locale) { AccountConfig::DEFAULT_VALUES['submitter_invitation_reminder_email'].call }
      end

      expect(texts.uniq.size).to eq(7)
      expect(texts).to all(match('subject' => include('{template.name}'),
                                 'body' => include('{template.name}', '{submitter.link}', '{account.name}')))
    end

    it 'uses the account language' do
      account.update!(locale: 'de-DE')

      expect(remind.subject).to start_with('Erinnerung:')
    end

    it 'uses the reminder text from the settings' do
      create(:account_config, account:, key: 'submitter_invitation_reminder_email',
                              value: { 'subject' => 'Still waiting: {{template.name}}', 'body' => 'Please sign soon' })

      mail = remind

      expect(mail.subject).to eq("Still waiting: #{template.name}")
      expect(mail.body.encoded).to include('Please sign soon', "/s/#{submitter.slug}")
      expect(mail.reply_to).to eq([author.email])
    end
  end

  describe 'the schedule' do
    it 'queues one sweep per interval across processes' do
      expect { 3.times { described_class::Scheduler.tick } }.to change { ProcessSubmitterRemindersJob.jobs.size }.by(1)
    end

    it 'keeps running when Redis is unavailable' do
      allow(described_class).to receive(:once).and_raise(RedisClient::CannotConnectError)

      expect { described_class::Scheduler.tick }.not_to raise_error
    end
  end
end
