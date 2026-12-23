class AddOptimizationRefsToProjectsAndScraps < ActiveRecord::Migration[8.0]
  def change
    add_reference :projects, :optimization, null: true, foreign_key: true, index: true

    add_column :scraps, :optimization_src_id, :bigint
    add_column :scraps, :optimization_dst_id, :bigint
    add_index :scraps, :optimization_src_id
    add_index :scraps, :optimization_dst_id
    add_foreign_key :scraps, :optimizations, column: :optimization_src_id
    add_foreign_key :scraps, :optimizations, column: :optimization_dst_id
  end
end
