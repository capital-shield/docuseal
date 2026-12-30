# frozen_string_literal: true

describe 'Entra SSO' do
  let(:tenant_id) { ENV.fetch('ENTRA_TENANT_ID') }
  let(:issuer) { "https://login.microsoftonline.com/#{tenant_id}/v2.0" }
  let(:signing_key) { OpenSSL::PKey::RSA.new(2048) }
  let(:oid) { '33333333-3333-3333-3333-333333333333' }
  let(:account) { create(:account) }
  let!(:admin) { create(:user, account:, email: 'admin@example.com', password: 'password') }
  let(:id_token_claims) do
    { iss: issuer, aud: ENV.fetch('ENTRA_CLIENT_ID'), sub: 'subject', tid: tenant_id, oid:,
      email: 'Sam.Jones@example.com', preferred_username: 'sjones@example.com', name: 'Sam Jones',
      iat: Time.current.to_i, exp: 1.hour.from_now.to_i }
  end

  before do
    jwk = JSON::JWK.new(signing_key.public_key, kid: 'key-1', use: 'sig')

    stub_request(:get, "#{issuer}/.well-known/openid-configuration").to_return_json(
      body: { issuer:, authorization_endpoint: "#{issuer}/authorize", token_endpoint: "#{issuer}/token",
              userinfo_endpoint: 'https://graph.microsoft.com/oidc/userinfo', jwks_uri: "#{issuer}/keys",
              response_types_supported: ['code'], subject_types_supported: ['pairwise'],
              id_token_signing_alg_values_supported: ['RS256'] }
    )
    stub_request(:get, "#{issuer}/keys").to_return_json(body: { keys: [jwk] })
    stub_request(:get, 'https://graph.microsoft.com/oidc/userinfo').to_return_json(
      body: { sub: 'subject', given_name: 'Sam', family_name: 'Jones' }
    )
  end

  def start_sign_in
    post '/auth/entra'

    Rack::Utils.parse_query(URI(response.location).query)
  end

  def sign_in_with_entra(claims: {}, key: signing_key, alg: :RS256, state: nil, token_body: nil)
    query = start_sign_in
    jwt = JSON::JWT.new({ **id_token_claims, nonce: query['nonce'], **claims })
    jwt.kid = 'key-1'
    id_token = alg == :none ? jwt.to_s : jwt.sign(key, alg).to_s

    stub_request(:post, "#{issuer}/token").to_return_json(
      body: token_body || { access_token: 'token', token_type: 'Bearer', expires_in: 3600, id_token: }
    )

    get '/auth/entra/callback', params: { code: 'code', state: state || query['state'] }
  end

  def expect_signed_in
    get '/settings/profile'
    expect(response).to have_http_status(:ok)
  end

  def expect_signed_out
    get '/settings/profile'
    expect(response).to redirect_to(new_user_session_path)
  end

  def expect_rejected
    expect(response).to redirect_to(new_user_session_path)
    expect(flash[:alert]).to be_present
    expect_signed_out
  end

  it 'shows the button on the sign in page' do
    get '/sign_in'

    expect(response.body).to include('Sign in with Microsoft', 'action="/auth/entra"')
  end

  it 'redirects to the tenant with state, nonce and PKCE' do
    query = start_sign_in

    expect(response.location).to start_with("#{issuer}/authorize?")
    expect(query).to include('client_id' => ENV.fetch('ENTRA_CLIENT_ID'), 'response_type' => 'code',
                             'scope' => 'openid profile email', 'code_challenge_method' => 'S256')
    expect(query['redirect_uri']).to end_with('/auth/entra/callback')
    expect(query.values_at('state', 'nonce', 'code_challenge')).to all(be_present)
  end

  it 'does not start signing in with a GET request' do
    expect { get '/auth/entra' }.to raise_error(ActionController::RoutingError)
  end

  describe 'signing in' do
    it 'creates a member' do
      expect { sign_in_with_entra }.to change(User, :count).by(1)

      expect(User.last).to have_attributes(email: 'sam.jones@example.com', first_name: 'Sam', last_name: 'Jones',
                                           role: 'member', account:, entra_oid: oid)
      expect_signed_in
    end

    it 'returns to the page that required signing in' do
      get '/settings/profile'
      sign_in_with_entra

      expect(response).to redirect_to('/settings/profile')
    end

    it 'finds the same user after the email changes' do
      sign_in_with_entra
      user = User.last
      delete '/sign_out'

      expect { sign_in_with_entra(claims: { email: 'sam.smith@example.com' }) }.not_to change(User, :count)
      expect(user.reload.email).to eq('sam.jones@example.com')
      expect_signed_in
    end

    it 'links an existing user and keeps the role' do
      expect { sign_in_with_entra(claims: { email: 'admin@example.com' }) }.not_to change(User, :count)

      expect(admin.reload).to have_attributes(entra_oid: oid, role: 'admin')
      expect_signed_in
    end

    it 'skips the DocuSeal two-factor setup' do
      create(:account_config, account:, key: AccountConfig::FORCE_MFA, value: true)
      sign_in_with_entra

      get '/'
      expect(response).to have_http_status(:ok)
    end
  end

  describe 'rejected identities' do
    it 'does not link a user that belongs to another Entra identity' do
      admin.update!(entra_oid: '44444444-4444-4444-4444-444444444444')
      sign_in_with_entra(claims: { email: 'admin@example.com' })

      expect(admin.reload.entra_oid).to eq('44444444-4444-4444-4444-444444444444')
      expect_rejected
    end

    it 'does not link a user from another account' do
      create(:user, account: create(:account), email: 'other@example.com')
      sign_in_with_entra(claims: { email: 'other@example.com' })

      expect_rejected
    end

    it 'does not sign in or recreate archived users' do
      create(:user, account:, email: 'sam.jones@example.com', archived_at: Time.current)

      expect { sign_in_with_entra }.not_to change(User, :count)
      expect_rejected

      User.last.update!(entra_oid: oid)
      sign_in_with_entra
      expect_rejected
    end

    {
      'another tenant' => { tid: '55555555-5555-5555-5555-555555555555' },
      'another issuer' => { iss: 'https://login.microsoftonline.com/55555555-5555-5555-5555-555555555555/v2.0' },
      'another app' => { aud: '66666666-6666-6666-6666-666666666666' },
      'an expired token' => { exp: 1.minute.ago.to_i },
      'a replayed nonce' => { nonce: 'other' },
      'no object id' => { oid: nil },
      'an invalid email' => { email: 'invalid', preferred_username: 'invalid' }
    }.each do |name, claims|
      it "rejects #{name}" do
        expect { sign_in_with_entra(claims:) }.not_to change(User, :count)
        expect_rejected
      end
    end

    it 'rejects tokens with a wrong or missing signature' do
      sign_in_with_entra(key: OpenSSL::PKey::RSA.new(2048))
      expect_rejected

      sign_in_with_entra(key: ENV.fetch('ENTRA_CLIENT_SECRET'), alg: :HS256)
      expect_rejected

      sign_in_with_entra(alg: :none)
      expect_rejected
    end

    it 'rejects a response without an ID token' do
      sign_in_with_entra(token_body: { access_token: 'token', token_type: 'Bearer' })
      expect_rejected
    end

    it 'rejects a wrong state' do
      sign_in_with_entra(state: 'other')
      expect_rejected
    end

    it 'handles errors returned by Entra' do
      query = start_sign_in
      get '/auth/entra/callback',
          params: { error: 'access_denied', error_description: '<b>x</b>', state: query['state'] }

      expect_rejected
      expect(flash[:alert]).not_to include('<b>')
    end

    it 'handles Entra being unavailable' do
      stub_request(:get, "#{issuer}/.well-known/openid-configuration").to_return(status: 503)
      post '/auth/entra'
      follow_redirect! if response.location.include?('/auth/')

      expect_rejected
    end
  end

  describe 'linked users' do
    let(:sign_in_params) { { user: { email: 'admin@example.com', password: 'password' } } }

    it 'signs out after 12 hours without a remember me cookie' do
      sign_in_with_entra
      expect(cookies['remember_user_token']).to be_blank

      travel_to(11.hours.from_now) { expect_signed_in }
      travel_to(13.hours.from_now) { expect_signed_out }
    end

    it 'ends sessions and remember me cookies from before linking' do
      post '/sign_in', params: sign_in_params
      expect_signed_in
      expect(cookies['remember_user_token']).to be_present

      admin.update!(entra_oid: oid)
      expect_signed_out

      expect(cookies['remember_user_token']).to be_blank
    end

    it 'does not accept a remember me cookie on its own' do
      post '/sign_in', params: sign_in_params
      remember_token = cookies['remember_user_token']
      reset!
      cookies['remember_user_token'] = remember_token
      admin.update!(entra_oid: oid)

      expect_signed_out
    end

    it 'does not accept passwords or send reset links' do
      admin.update!(entra_oid: oid)

      post '/sign_in', params: sign_in_params
      expect_signed_out

      expect { post '/password', params: { user: { email: admin.email } } }
        .not_to(change { ActionMailer::Base.deliveries.size })
      expect(admin.reload.reset_password_token).to be_nil
    end

    it 'does not sign in with an earlier reset link' do
      token = admin.send_reset_password_instructions
      admin.update!(entra_oid: oid)

      put '/password', params: { user: { reset_password_token: token, password: 'new-password',
                                         password_confirmation: 'new-password' } }

      expect_signed_out
    end

    it 'can sign in with Entra after failed password attempts lock the user' do
      admin.update!(entra_oid: oid, locked_at: Time.current, failed_attempts: 20)
      sign_in_with_entra

      expect_signed_in
    end

    it 'can use passwords again when SSO is turned off' do
      admin.update!(entra_oid: oid)
      allow(EntraSso).to receive(:enabled?).and_return(false)

      post '/sign_in', params: sign_in_params
      expect_signed_in
    end
  end

  it 'still accepts passwords from users who are not linked' do
    post '/sign_in', params: { user: { email: 'admin@example.com', password: 'password' } }

    expect_signed_in
  end

  describe 'configuration' do
    def with_env(values)
      original = ENV.to_h.slice(*values.keys)
      ENV.update(values)
      yield
    ensure
      ENV.update(original)
    end

    it 'is disabled without settings and fails on incomplete or shared tenant settings' do
      with_env('ENTRA_TENANT_ID' => '', 'ENTRA_CLIENT_ID' => '', 'ENTRA_CLIENT_SECRET' => '') do
        expect(EntraSso.enabled?).to be(false)
      end

      with_env('ENTRA_CLIENT_SECRET' => '') do
        expect { EntraSso.enabled? }.to raise_error(EntraSso::ConfigurationError, /ENTRA_CLIENT_SECRET/)
      end

      with_env('ENTRA_TENANT_ID' => 'common') do
        expect { EntraSso.enabled? }.to raise_error(EntraSso::ConfigurationError, /GUID/)
      end
    end
  end
end
