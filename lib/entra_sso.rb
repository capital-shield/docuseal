# frozen_string_literal: true

# Single-tenant Microsoft Entra ID sign-in, enabled with the ENTRA_* environment variables.
# Who can sign in is controlled in Entra by assigning users or a security group to the app.
module EntraSso
  GUID_REGEXP = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
  SESSION_KEY = 'entra_sso'
  # Access removed in Entra takes effect once the session expires and the user has to sign in again.
  SESSION_DURATION = 12.hours
  ENV_KEYS = %w[ENTRA_TENANT_ID ENTRA_CLIENT_ID ENTRA_CLIENT_SECRET].freeze

  ConfigurationError = Class.new(StandardError)
  InvalidIdentity = Class.new(StandardError)
  AccessDenied = Class.new(StandardError)

  class Strategy < OmniAuth::Strategies::OpenIDConnect
    PROVIDER_ERRORS = [
      OpenIDConnect::ResponseObject::IdToken::InvalidToken,
      OpenIDConnect::Discovery::DiscoveryFailed,
      OpenIDConnect::Exception,
      JSON::JWT::Exception,
      JSON::JWK::Set::KidNotFound,
      AttrRequired::AttrMissing,
      Faraday::Error
    ].freeze

    option :name, 'entra'

    def request_phase
      super
    rescue *PROVIDER_ERRORS => e
      fail!(:provider_error, e)
    end

    def callback_phase
      super
    rescue *PROVIDER_ERRORS => e
      fail!(:provider_error, e)
    end
  end

  module_function

  def enabled?
    return false if ENV['MULTITENANT'] == 'true' || ENV['DEMO'] == 'true'

    missing_keys = ENV_KEYS.select { |key| ENV[key].blank? }

    return false if missing_keys == ENV_KEYS

    raise ConfigurationError, "Missing #{missing_keys.join(', ')}" if missing_keys.present?

    # Shared endpoints such as "common" would let in accounts from any organization.
    raise ConfigurationError, 'ENTRA_TENANT_ID must be a tenant GUID' unless ENV['ENTRA_TENANT_ID'].match?(GUID_REGEXP)

    true
  end

  def tenant_id
    ENV['ENTRA_TENANT_ID'].to_s.downcase
  end

  def strategy_options
    {
      strategy_class: Strategy,
      issuer: "https://login.microsoftonline.com/#{tenant_id}/v2.0",
      discovery: true,
      scope: %i[openid profile email],
      response_type: :code,
      client_signing_alg: :RS256,
      pkce: true,
      client_options: { identifier: ENV.fetch('ENTRA_CLIENT_ID'), secret: ENV.fetch('ENTRA_CLIENT_SECRET') },
      setup: lambda { |env|
        env['omniauth.strategy'].options.client_options.redirect_uri =
          Rails.application.routes.url_helpers.user_entra_omniauth_callback_url(**Docuseal.default_url_options)
      }
    }
  end

  # Users are matched by the immutable Entra object id. Email is only used to link an existing user once.
  def find_or_create_user!(claims)
    claims = claims.to_h.with_indifferent_access

    oid = claims[:oid].to_s.downcase

    raise InvalidIdentity, 'Unexpected tenant' if claims[:tid].to_s.downcase != tenant_id
    raise InvalidIdentity, 'Missing object id' unless oid.match?(GUID_REGEXP)

    user = User.find_by(entra_oid: oid) || link_or_create_user!(claims, oid)

    raise AccessDenied, "User #{user.id} is not active" unless user.active_for_authentication?

    user
  rescue ActiveRecord::RecordNotUnique
    User.find_by(entra_oid: oid) || raise(AccessDenied, 'User already exists')
  end

  def link_or_create_user!(claims, oid)
    email = (claims[:email].presence || claims[:preferred_username]).to_s.strip.downcase
    account = Account.order(:id).first

    raise AccessDenied, 'Account is not set up' if account.nil? || account.archived_at?

    user = User.find_by(email:)

    return create_user!(claims, account:, email:, oid:) unless user

    if user.account_id != account.id || user.entra_oid? || user.archived_at?
      raise AccessDenied, "User #{user.id} can't be linked"
    end

    user.update_columns(entra_oid: oid, updated_at: Time.current)

    user
  end

  def create_user!(claims, account:, email:, oid:)
    first_name, last_name = claims[:name].to_s.split(' ', 2)

    account.users.create!(email:,
                          entra_oid: oid,
                          role: User::MEMBER_ROLE,
                          first_name: claims[:given_name].presence || first_name.presence || email.split('@').first,
                          last_name: claims[:family_name].presence || last_name,
                          password: SecureRandom.base58(64))
  rescue ActiveRecord::RecordInvalid => e
    raise InvalidIdentity, e.message
  end

  def start_session(session, user)
    session[SESSION_KEY] = { 'user_id' => user.id, 'at' => Time.current.to_i }
  end

  def active_session?(session, user)
    data = session[SESSION_KEY]

    data.present? && data['user_id'] == user.id && data['at'].to_i > SESSION_DURATION.ago.to_i
  end
end
