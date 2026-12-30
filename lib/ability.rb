# frozen_string_literal: true

class Ability
  include CanCan::Ability

  def initialize(user)
    if user.full_access?
      full_access(user)
    else
      member_access(user)
    end
  end

  private

  def full_access(user)
    can %i[read create update], Template, Abilities::TemplateConditions.collection(user) do |template|
      Abilities::TemplateConditions.entity(template, user:, ability: 'manage')
    end

    can :destroy, Template, account_id: user.account_id
    can :manage, TemplateFolder, account_id: user.account_id
    can :manage, TemplateSharing, template: { account_id: user.account_id }
    can :manage, Submission, account_id: user.account_id
    can :manage, Submitter, account_id: user.account_id
    can :manage, User, account_id: user.account_id
    can :manage, EncryptedConfig, account_id: user.account_id
    can :manage, EncryptedUserConfig, user_id: user.id
    can :manage, AccountConfig, account_id: user.account_id
    can :manage, UserConfig, user_id: user.id
    can :manage, Account, id: user.account_id
    can :manage, AccessToken, user_id: user.id
    can :manage, McpToken, user_id: user.id
    can :manage, WebhookUrl, account_id: user.account_id

    can :manage, :mcp
  end

  def member_access(user)
    member_templates_access(user)
    member_submissions_access(user)

    can :manage, User, id: user.id
    cannot :index, User

    can :manage, EncryptedUserConfig, user_id: user.id
    can :manage, UserConfig, user_id: user.id
  end

  def member_templates_access(user)
    conditions = Abilities::MemberConditions

    can :create, Template, account_id: user.account_id, author_id: user.id

    can :read, Template, conditions.templates(user) do |template|
      conditions.template?(template, user)
    end

    can :update, Template, Template.where(account_id: user.account_id, author_id: user.id) do |template|
      conditions.editable_template?(template, user)
    end

    can :destroy, Template, Template.where(account_id: user.account_id, author_id: user.id) do |template|
      conditions.destroyable_template?(template, user)
    end

    can :read, TemplateFolder, conditions.folders(user) do |folder|
      conditions.folders(user).exists?(id: folder.id)
    end

    can %i[create update], TemplateFolder, account_id: user.account_id, author_id: user.id
  end

  def member_submissions_access(user)
    conditions = Abilities::MemberConditions

    can :create, Submission, account_id: user.account_id

    can %i[read update destroy], Submission, conditions.submissions(user) do |submission|
      conditions.submission?(submission, user)
    end

    can %i[read update], Submitter, conditions.submitters(user) do |submitter|
      conditions.submitter?(submitter, user)
    end
  end
end
