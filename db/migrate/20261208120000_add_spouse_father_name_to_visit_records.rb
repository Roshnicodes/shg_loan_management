class AddSpouseFatherNameToVisitRecords < ActiveRecord::Migration[8.1]
  def change
    add_column :visit_records, :spouse_father_name, :string
  end
end
