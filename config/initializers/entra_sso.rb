# frozen_string_literal: true

OmniAuth.config.logger = Rails.logger
OmniAuth.config.full_host = lambda { |_env|
  Rails.application.routes.url_helpers.root_url(**Docuseal.default_url_options).chomp('/')
}

# Signs out Entra users whose session wasn't started with Entra or is too old. This also covers
# passwords, password reset links and "remember me" cookies from before the user was linked.
Warden::Manager.after_set_user(scope: :user) do |user, warden, options|
  if user.entra_only? && !EntraSso.active_session?(warden.raw_session, user)
    warden.raw_session.delete(EntraSso::SESSION_KEY)
    warden.logout(options[:scope])
  end
end
