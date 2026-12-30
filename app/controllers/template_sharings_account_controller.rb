# frozen_string_literal: true

class TemplateSharingsAccountController < ApplicationController
  load_and_authorize_resource :template, parent: true

  before_action do
    authorize!(:manage, TemplateSharing.new(template: @template))
  end

  def create
    # In test mode a sharing row for the account itself would list the template as shared from another account.
    return head :unprocessable_content if current_account.testing? || @template.account_id != current_account.id

    if params[:value] == '1'
      TemplateSharing.create_with(ability: :read)
                     .find_or_create_by!(account: current_account, template: @template)
    else
      TemplateSharing.find_by(account: current_account, template: @template)&.destroy!
    end

    head :ok
  end
end
