class CreateOptimizations < ActiveRecord::Migration[8.0]
  def change
    create_table :optimizations do |t|
      t.string :status, null: false, default: "pendiente"
      t.binary :plans_zip

      t.timestamps
    end
  end
end
