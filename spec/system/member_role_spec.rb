# frozen_string_literal: true

RSpec.describe 'Member role' do
  let(:account) { create(:account) }
  let!(:admin) { create(:user, account:) }
  let!(:template) { create(:template, account:, author: admin, only_field_types: %w[text]) }

  it 'invites a member' do
    sign_in(admin)
    visit settings_users_path

    click_link 'New User'

    within '#modal' do
      fill_in 'First name', with: 'Sam'
      fill_in 'Last name', with: 'Jones'
      fill_in 'Email', with: 'sam.jones@example.com'
      fill_in 'Password', with: 'password'
      select 'Member', from: 'Role'
      click_button 'Submit'
    end

    expect(page).to have_content('sam.jones@example.com')
    expect(User.last.role).to eq('member')
  end

  it 'shares a template with all members from preferences' do
    sign_in(admin)
    visit template_path(template)

    find("a[href='#{template_preferences_path(template)}']", match: :first).click

    within '#modal' do
      check 'Share template with all members'
    end

    Timeout.timeout(5) { sleep 0.1 until TemplateSharing.exists?(template:, account:) }

    member = create(:user, account:, role: User::MEMBER_ROLE)

    sign_in(member)
    visit root_path

    expect(page).to have_content(template.name)
  end

  it 'opens the builder without shared custom fields for a member' do
    member = create(:user, account:, role: User::MEMBER_ROLE)
    own_template = create(:template, account:, author: member, only_field_types: %w[text])

    sign_in(member)
    visit edit_template_path(own_template)

    expect(page).to have_css('template-builder[data-with-custom-fields="false"]')
    expect(page).to have_content(own_template.name)
  end
end
