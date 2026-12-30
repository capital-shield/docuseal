# frozen_string_literal: true

class EntraSsoController < Devise::OmniauthCallbacksController
  around_action :with_browser_locale

  def entra
    user = EntraSso.find_or_create_user!(request.env['omniauth.auth'].extra.raw_info)

    EntraSso.start_session(session, user)

    sign_in_and_redirect(user, event: :authentication)
  rescue EntraSso::InvalidIdentity => e
    reject_sign_in(e, I18n.t('unable_to_sign_in_with_microsoft_please_try_again'))
  rescue EntraSso::AccessDenied => e
    reject_sign_in(e, I18n.t('your_microsoft_account_does_not_have_access_please_contact_your_administrator'))
  end

  def failure
    reject_sign_in(request.env['omniauth.error'] || request.env['omniauth.error.type'],
                   I18n.t('unable_to_sign_in_with_microsoft_please_try_again'))
  end

  private

  def reject_sign_in(error, message)
    Rails.logger.warn("Entra sign in failed: #{error.class} #{error}")

    redirect_to new_user_session_path, alert: message
  end
end
