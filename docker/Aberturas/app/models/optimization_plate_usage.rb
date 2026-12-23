class OptimizationPlateUsage < ApplicationRecord
  belongs_to :optimization
  belongs_to :glassplate

  validates :quantity, presence: true, numericality: { greater_than: 0 }
end
