# frozen_string_literal: true

describe 'Pro placeholders' do
  let(:account) { create(:account) }
  let(:admin) { create(:user, account:) }
  let(:template) { create(:template, account:, author: admin) }
  let(:upsell) do
    %r{docuseal\.com/(sign_up|pricing|on_premises)|console\.docuseal|console_redirect|/upgrade|DocuSeal Pro}i
  end

  before { sign_in(admin) }

  it 'shows no upgrade prompts or console links in settings' do
    %w[/settings/profile /settings/account /settings/email /settings/storage /settings/notifications /settings/esign
       /settings/personalization /settings/users /settings/api /settings/webhooks].each do |path|
      get path

      expect(response).to have_http_status(:ok), path
      expect(response.body).not_to match(upsell), path
      expect(response.body).not_to match(%r{/settings/(sms|sso)|>\s*(Upgrade|Plans|Console)\s*<}), path
    end
  end

  it 'shows no upgrade prompts on templates and submissions' do
    submission = create(:submission, :with_submitters, template:, created_by_user: admin)
    submission.submitters.first.update!(phone: '+61400000000')

    ["/templates/#{template.id}", "/templates/#{template.id}/submissions/new", "/templates/#{template.id}/code_modal",
     "/templates/#{template.id}/preferences", "/submissions/#{submission.id}",
     "/submitters/#{submission.submitters.first.id}/edit"].each do |path|
      get path

      expect(response).to have_http_status(:ok), path
      expect(response.body).not_to match(upsell), path
    end
  end

  it 'offers only the ways to add recipients that work' do
    get "/templates/#{template.id}/submissions/new"

    expect(response.body).to include('option_email', 'option_detailed')
    expect(response.body).not_to include('option_phone')
    expect(response.body).not_to include('option_list')
  end

  it 'has no SMS or SAML placeholder pages' do
    %w[/settings/sms /settings/sso].each do |path|
      expect { get(path) }.to raise_error(ActionController::RoutingError)
    end
  end

  it 'keeps the DocuSeal attribution' do
    sign_out(admin)
    get '/sign_in'

    expect(response.body).to include('DocuSeal', Docuseal::SOURCE_CODE_URL)
  end
end
