class CreateOptimizationPlateUsages < ActiveRecord::Migration[8.0]
  def change
    create_table :optimization_plate_usages do |t|
      t.references :optimization, null: false, foreign_key: true
      t.references :glassplate, null: false, foreign_key: true
      t.integer :quantity, null: false

      t.timestamps
    end
  end
end
