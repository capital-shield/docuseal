# frozen_string_literal: true

module Abilities
  # Record visibility for the member role: members see only what they own, plus read-only
  # access to templates an admin has shared with the whole account.
  module MemberConditions
    module_function

    def templates(user)
      templates = Template.where(account_id: user.account_id)
      shared = TemplateSharing.where(account_id: user.account_id).select(:template_id)

      templates.where(author_id: user.id).or(templates.where(id: shared))
    end

    def template?(template, user)
      return false if template.account_id != user.account_id

      template.author_id == user.id || template_shared?(template)
    end

    # Submissions without a creator come from the template's public link and belong to the template author.
    def submissions(user)
      submissions = Submission.where(account_id: user.account_id)
      own_templates = Template.where(account_id: user.account_id, author_id: user.id).select(:id)

      submissions.where(created_by_user_id: user.id)
                 .or(submissions.where(created_by_user_id: nil, template_id: own_templates))
    end

    def submission?(submission, user)
      return false if submission.account_id != user.account_id
      return submission.created_by_user_id == user.id if submission.created_by_user_id

      submission.template.present? && submission.template.author_id == user.id
    end

    def submitters(user)
      Submitter.where(account_id: user.account_id, submission_id: submissions(user).select(:id))
    end

    def submitter?(submitter, user)
      submitter.account_id == user.account_id && submission?(submitter.submission, user)
    end

    # Sharing turns a template into a company template that only admins can change. Destroying a template also
    # destroys its submissions, so members can't remove one that other users have already sent documents from.
    def editable_template?(template, user)
      template.account_id == user.account_id && template.author_id == user.id && !template_shared?(template)
    end

    def destroyable_template?(template, user)
      editable_template?(template, user) &&
        !Submission.where(template_id: template.id).where.not(id: submissions(user).select(:id)).exists?
    end

    # Folder names can be sensitive, so members only see folders they created or that hold a visible template.
    def folders(user)
      folders = TemplateFolder.where(account_id: user.account_id)
      folder_ids = templates(user).select(:folder_id)
      parent_ids = TemplateFolder.where(id: folder_ids).where.not(parent_folder_id: nil).select(:parent_folder_id)

      folders.where(author_id: user.id)
             .or(folders.where(name: TemplateFolder::DEFAULT_NAME))
             .or(folders.where(id: folder_ids))
             .or(folders.where(id: parent_ids))
    end

    def template_shared?(template)
      template.template_sharings.to_a.any? { |sharing| sharing.account_id == template.account_id }
    end
  end
end
