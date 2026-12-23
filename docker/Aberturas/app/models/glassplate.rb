class Glassplate < ApplicationRecord
  has_many :optimization_plate_usages, dependent: :destroy

  # Color validation
  validates :color, presence: true
  validates :color, inclusion: { in: ["INC", "STB", "GRS", "BRC", "BLS", "STG", "NTR"] }

  # Glass type validation
  validates :glass_type, presence: true
  validates :glass_type, inclusion: { in: ["LAM", "FLO", "COL"] }

  # Validations for width and height
  validates :width, :height, presence: true, numericality: { greater_than: 0 }

  # Thickness validation
  validates :thickness, presence: true
  validates :thickness, inclusion: { in: [ "3+3", "4+4", "5+5", "5mm" ] }

  # Quantity validation
  validates :quantity, presence: true, numericality: { greater_than_or_equal_to: 0 }
  validate :quantity_not_below_reserved

  def full_description
    "#{glass_type} #{thickness} - #{color}"
  end

  # Sum of quantity reserved by optimizations that are still pending
  # confirmation (not yet confirmed, not cancelled).
  def reserved_quantity
    optimization_plate_usages
      .joins(:optimization)
      .where(optimizations: { status: "pendiente" })
      .sum(:quantity)
  end

  # Stock quantity still free to be reserved by a new optimization.
  def available_quantity
    [ quantity.to_f - reserved_quantity, 0 ].max
  end

  private

  def quantity_not_below_reserved
    return if quantity.nil?

    reserved = persisted? ? reserved_quantity : 0
    return if quantity >= reserved

    errors.add(:quantity, "no puede ser menor a la cantidad reservada (#{reserved})")
  end
end
