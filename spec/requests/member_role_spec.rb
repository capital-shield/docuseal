# frozen_string_literal: true

describe 'Member role' do
  let(:account) { create(:account) }
  let!(:admin) { create(:user, account:) }
  let(:member) { create(:user, account:, role: User::MEMBER_ROLE) }
  let(:other_member) { create(:user, account:, role: User::MEMBER_ROLE) }

  let!(:own_template) { create_template('Own Template', member, 'Own Folder') }
  let!(:private_template) { create_template('Private Template', admin, 'Redundancies Folder') }
  let!(:shared_template) { create_template('Shared Template', admin, 'Company Folder') }

  let!(:own_submission) { create_submission(own_template, member) }
  let!(:own_shared_submission) { create_submission(shared_template, member) }
  let!(:private_submission) { create_submission(private_template, admin) }
  let!(:admin_shared_submission) { create_submission(shared_template, admin) }
  let!(:other_shared_submission) { create_submission(shared_template, other_member) }

  let(:visible_submissions) { [own_submission, own_shared_submission] }
  let(:hidden_submissions) { [private_submission, admin_shared_submission, other_shared_submission] }
  let(:headers) { { 'x-auth-token': member.access_token.token } }

  before { TemplateSharing.create!(template: shared_template, account:, ability: :read) }

  def create_template(name, author, folder_name)
    folder = create(:template_folder, account:, author:, name: folder_name)

    create(:template, account:, author:, folder:, name:, only_field_types: %w[text])
  end

  def create_submission(template, user)
    create(:submission, :with_submitters, template:, created_by_user: user)
  end

  def response_ids
    response.parsed_body['data'].pluck('id')
  end

  def listed_submission_ids
    response.body.scan(%r{href="/submissions/(\d+)"}).flatten.map(&:to_i).uniq
  end

  def expect_denied
    expect(response).to redirect_to(root_path)
    expect(flash[:alert]).to be_present
  end

  describe 'API' do
    it 'lists only visible submissions' do
      get('/api/submissions', headers:)
      expect(response_ids).to match_array(visible_submissions.map(&:id))
    end

    it 'keeps the scope when filtering submissions by template, author or slug' do
      get("/api/submissions?template_id=#{shared_template.id}", headers:)
      expect(response_ids).to eq([own_shared_submission.id])

      get("/api/submissions?author=#{CGI.escape(admin.email)}", headers:)
      expect(response_ids).to be_empty

      get("/api/submissions?slug=#{private_submission.slug}", headers:)
      expect(response_ids).to be_empty
    end

    it 'lists only visible submitters, including when filtered by template' do
      get('/api/submitters', headers:)
      expect(response_ids).to match_array(visible_submissions.flat_map(&:submitter_ids))

      get("/api/submitters?template_id=#{shared_template.id}", headers:)
      expect(response_ids).to match_array(own_shared_submission.submitter_ids)

      get("/api/submitters?template_id=#{private_template.id}", headers:)
      expect(response_ids).to be_empty
    end

    it 'lists only own and shared templates' do
      get('/api/templates', headers:)
      expect(response_ids).to contain_exactly(own_template.id, shared_template.id)
    end

    it 'lists only visible completed events' do
      Submitter.update_all(completed_at: 1.minute.ago)
      Submission.update_all(completed_at: 1.minute.ago)

      get('/api/events/submission/completed', headers:)
      expect(response.parsed_body['data'].map { |e| e['data']['id'] }).to match_array(visible_submissions.map(&:id))

      get('/api/events/form/completed', headers:)
      expect(response.parsed_body['data'].map { |e| e['data']['id'] })
        .to match_array(visible_submissions.flat_map(&:submitter_ids))
    end

    it 'denies reading and changing hidden records' do
      hidden_submissions.each do |submission|
        get("/api/submissions/#{submission.id}", headers:)
        expect(response).to have_http_status(:forbidden)

        get("/api/submissions/#{submission.id}/documents", headers:)
        expect(response).to have_http_status(:forbidden)

        delete("/api/submissions/#{submission.id}", headers:)
        expect(response).to have_http_status(:forbidden)

        put("/api/submitters/#{submission.submitters.first.id}", headers:, params: { name: 'Changed' }, as: :json)
        expect(response).to have_http_status(:forbidden)
      end

      get("/api/templates/#{private_template.id}", headers:)
      expect(response).to have_http_status(:forbidden)

      [private_template, shared_template].each do |template|
        put("/api/templates/#{template.id}", headers:, params: { name: 'Changed' }, as: :json)
        expect(response).to have_http_status(:forbidden)

        delete("/api/templates/#{template.id}", headers:, params: { permanently: true }, as: :json)
        expect(response).to have_http_status(:forbidden)
      end
    end

    it 'sends from a shared template but not from a private one' do
      params = { send_email: false, submitters: [{ role: 'First Party', email: 'signer@example.com' }] }

      expect do
        post('/api/submissions', headers:, params: params.merge(template_id: shared_template.id), as: :json)
      end.to change(Submission.where(created_by_user: member), :count).by(1)

      expect do
        post('/api/submissions', headers:, params: params.merge(template_id: private_template.id), as: :json)
      end.not_to change(Submission, :count)

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe 'MCP' do
    it 'is forbidden even with an existing token' do
      create(:account_config, account:, key: AccountConfig::ENABLE_MCP_KEY, value: true)
      token = member.mcp_tokens.create!(name: 'Test').token

      post '/mcp', headers: { Authorization: "Bearer #{token}", 'Content-Type': 'application/json' },
                   params: { jsonrpc: '2.0', id: 1, method: 'tools/call',
                             params: { name: 'search_documents', arguments: { q: '' } } }.to_json

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe 'web' do
    before { sign_in(member) }

    it 'shows only visible records on dashboards' do
      get '/templates'
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Own Folder', 'Company Folder')
      expect(response.body).not_to include('Redundancies Folder')

      get '/submissions'
      expect(response).to have_http_status(:ok)
      expect(listed_submission_ids).to match_array(visible_submissions.map(&:id))
    end

    it 'shows only own submissions on a shared template' do
      get "/templates/#{shared_template.id}"
      expect(response).to have_http_status(:ok)
      expect(listed_submission_ids).to eq([own_shared_submission.id])
    end

    it 'exports only own submissions from a shared template' do
      get "/templates/#{shared_template.id}/submissions_export.csv"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(own_shared_submission.submitters.first.email)
      expect(response.body).not_to include(admin_shared_submission.submitters.first.email)
      expect(response.body).not_to include(other_shared_submission.submitters.first.email)
    end

    it 'does not leak hidden records through search and autocomplete' do
      get '/search', params: { q: 'Template' }
      expect(response.body).to include('Own Template', 'Shared Template')
      expect(response.body).not_to include('Private Template')

      email = private_submission.submitters.first.email

      get '/search', params: { q: own_submission.submitters.first.email }
      expect(listed_submission_ids).to eq([own_submission.id])

      get '/search', params: { q: email }
      expect(listed_submission_ids).to be_empty

      get '/submitters_autocomplete', params: { q: email, field: 'email' }
      expect(response.parsed_body).to be_empty

      get '/template_folders_autocomplete', params: { q: 'Folder' }
      expect(response.parsed_body.pluck('name')).to contain_exactly('Own Folder', 'Company Folder')
    end

    it 'searches the same way with fulltext search enabled' do
      SearchEntries.reindex_all
      allow(Docuseal).to receive(:fulltext_search?).and_return(true)

      get '/search', params: { q: 'Template' }
      expect(response.body).to include('Own Template', 'Shared Template')
      expect(response.body).not_to include('Private Template')

      get '/submitters_autocomplete', params: { q: private_submission.submitters.first.email, field: 'email' }
      expect(response.parsed_body).to be_empty
    end

    it 'denies opening hidden records' do
      ["/templates/#{private_template.id}", "/templates/#{private_template.id}/edit",
       "/templates/#{private_template.id}/preview", "/templates/#{private_template.id}/clone/new",
       "/templates/#{private_template.id}/submissions/new", "/folders/#{private_template.folder_id}",
       *hidden_submissions.flat_map do |s|
         ["/submissions/#{s.id}", "/submissions/#{s.id}/download", "/submissions/#{s.id}/events",
          "/submitters/#{s.submitters.first.id}/edit"]
       end].each do |path|
        get path
        expect_denied
      end
    end

    it 'reads but does not change a shared template' do
      get "/templates/#{shared_template.id}/preview"
      expect(response).to have_http_status(:ok)

      get "/templates/#{shared_template.id}/submissions/new"
      expect(response).to have_http_status(:ok)

      get "/templates/#{shared_template.id}/edit"
      expect_denied

      put "/templates/#{shared_template.id}", params: { template: { name: 'Changed' } }
      expect_denied

      post "/templates/#{shared_template.id}/preferences",
           params: { template: { preferences: { bcc_completed: 'a@b.co' } } }
      expect_denied

      expect(shared_template.reload).to have_attributes(name: 'Shared Template', preferences: {})
    end

    it 'does not save the email message to a shared template' do
      post "/templates/#{shared_template.id}/submissions",
           params: { emails: 'new-signer@example.com', is_custom_message: '1', save_message: '1',
                     subject: 'Changed subject', body: 'Changed body' }

      expect(Submission.last).to have_attributes(created_by_user: member, template: shared_template)
      expect(shared_template.reload.preferences).to eq({})
    end

    it 'clones a shared template as its own' do
      expect { post "/templates/#{shared_template.id}/clone", params: { template: { name: 'My Copy' } } }
        .to change(Template.where(author: member, name: 'My Copy'), :count).by(1)

      get "/templates/#{Template.last.id}/edit"
      expect(response).to have_http_status(:ok)
    end

    it 'creates and edits own templates' do
      post '/templates', params: { template: { name: 'Created' } }
      template = Template.last

      expect(template).to have_attributes(name: 'Created', author: member, account:)

      put "/templates/#{template.id}", params: { template: { name: 'Renamed' } }
      expect(template.reload.name).to eq('Renamed')
    end

    it 'does not change or remove own template once it is shared' do
      TemplateSharing.create!(template: own_template, account:, ability: :read)

      put "/templates/#{own_template.id}", params: { template: { name: 'Changed' } }
      expect_denied

      delete "/templates/#{own_template.id}", params: { permanently: true }
      expect_denied
    end

    it 'does not remove own template used by other users, even after sharing stops' do
      submission = create_submission(own_template, other_member)

      delete "/templates/#{own_template.id}", params: { permanently: true }

      expect_denied
      expect(Submission.exists?(submission.id)).to be(true)
    end

    it 'permanently removes own template with only own submissions' do
      delete "/templates/#{own_template.id}", params: { permanently: true }

      expect(Template.exists?(own_template.id)).to be(false)
    end

    it 'sees public link submissions of own templates only' do
      own_link = create(:submission, :with_submitters, template: own_template, created_by_user: nil, source: :link)
      shared_link =
        create(:submission, :with_submitters, template: shared_template, created_by_user: nil, source: :link)

      get "/submissions/#{own_link.id}"
      expect(response).to have_http_status(:ok)

      get "/submissions/#{shared_link.id}"
      expect_denied
    end

    it 'sees documents it signed itself from a shared template' do
      patch "/start_form_self/#{shared_template.id}"

      submission = Submission.where(source: :self).last

      expect(submission.created_by_user).to eq(member)

      get "/submissions/#{submission.id}"
      expect(response).to have_http_status(:ok)
    end

    it 'denies admin settings' do
      %w[/settings/account /settings/users /settings/users/archived /settings/email /settings/storage /settings/esign
         /settings/sso /settings/sms /settings/webhooks /settings/api /settings/mcp /settings/notifications
         /settings/personalization /users/new].each do |path|
        get path
        expect_denied
      end
    end

    it 'shows only personal links in settings' do
      get '/settings'
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(settings_profile_index_path)

      [settings_account_path, settings_users_path, settings_webhooks_path, settings_esign_path,
       settings_api_index_path, settings_mcp_index_path, settings_email_index_path].each do |path|
        expect(response.body).not_to include(%(href="#{path}"))
      end
    end

    it 'does not change its own role or email, or manage users' do
      email = member.email

      patch '/settings/profile/update_contact',
            params: { user: { first_name: 'New', email: 'signer@example.com', role: 'admin' } }
      expect(member.reload).to have_attributes(first_name: 'New', email:, role: 'member')

      put "/users/#{member.id}", params: { user: { role: 'admin', email: 'signer@example.com' } }
      expect_denied
      expect(member.reload).to have_attributes(email:, role: 'member')

      expect { post '/users', params: { user: { email: 'new@example.com', first_name: 'A', role: 'admin' } } }
        .not_to change(User, :count)

      put "/users/#{admin.id}", params: { user: { first_name: 'Changed' } }
      expect_denied
    end

    it 'does not change account settings, custom fields or sharing' do
      post '/account_custom_fields', params: { value: [{ uuid: SecureRandom.uuid, name: 'Field', type: 'text' }] }
      expect_denied

      post '/account_configs', params: { account_config: { key: AccountConfig::FORCE_MFA, value: '1' } }
      expect_denied

      expect(AccountConfig.count).to eq(0)

      expect { post '/template_sharings_account', params: { template_id: own_template.id, value: '1' } }
        .not_to change(TemplateSharing, :count)
      expect_denied

      post '/testing_account'
      expect_denied
    end
  end

  describe 'admin' do
    before { sign_in(admin) }

    it 'shares a template with members and stops sharing it' do
      2.times { post '/template_sharings_account', params: { template_id: private_template.id, value: '1' } }
      expect(response).to have_http_status(:ok)
      expect(Ability.new(member)).to be_can(:read, private_template.reload)

      post '/template_sharings_account', params: { template_id: private_template.id, value: '0' }
      expect(Ability.new(member)).to be_cannot(:read, private_template.reload)
    end

    it 'sees everything' do
      get('/api/submissions', headers: { 'x-auth-token': admin.access_token.token })
      expect(response_ids).to match_array((visible_submissions + hidden_submissions).map(&:id))
    end

    it 'changes a user to a member' do
      put "/users/#{other_member.id}", params: { user: { role: 'admin' } }
      expect(other_member.reload.role).to eq('admin')

      put "/users/#{other_member.id}", params: { user: { role: 'member' } }
      expect(other_member.reload.role).to eq('member')
    end
  end

  it 'gives unknown roles member access' do
    user = create(:user, account:, role: 'viewer')

    expect(Ability.new(user)).to be_cannot(:read, private_template)
    expect(Ability.new(user)).to be_cannot(:manage, EncryptedConfig)
  end
end
