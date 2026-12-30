# frozen_string_literal: true

class AddEntraOidToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :entra_oid, :string
    add_index :users, :entra_oid, unique: true
  end
end
