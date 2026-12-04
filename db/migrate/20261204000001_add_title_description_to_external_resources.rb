class AddTitleDescriptionToExternalResources < ActiveRecord::Migration[6.1]
  def change
    add_column :external_resources, :title, :string
    add_column :external_resources, :description, :text
    add_column :external_publish_tasks, :description, :text
  end
end
