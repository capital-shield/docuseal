# frozen_string_literal: true

describe 'Landing and source code link' do
  let(:account) { create(:account) }
  let!(:user) { create(:user, account:) }
  let(:source_code_link) { %(href="#{Docuseal::SOURCE_CODE_URL}") }

  it 'sends signed out visitors to the sign in page with attribution' do
    get '/'
    expect(response).to redirect_to(new_user_session_path)

    follow_redirect!
    expect(response.body).to include('Powered by', %(href="#{Docuseal::PRODUCT_URL}"), source_code_link)
  end

  it 'sends visitors to the setup page before the first user exists' do
    user.destroy!

    get '/'
    expect(response).to redirect_to(setup_index_path)
  end

  it 'offers the source code to external signers' do
    template = create(:template, account:, author: user, only_field_types: %w[text])
    submission = create(:submission, :with_submitters, template:, created_by_user: user)

    get "/s/#{submission.submitters.first.slug}"
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('Powered by', source_code_link)
  end

  it 'offers the source code to signed in members' do
    sign_in(create(:user, account:, role: User::MEMBER_ROLE))

    get '/settings/profile'
    expect(response.body).to include(source_code_link)
  end
end
