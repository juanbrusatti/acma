class Scrap < ApplicationRecord
  # Columns that are always safe to change, even when the scrap is reserved
  # by a pending optimization.
  ALWAYS_EDITABLE_ATTRIBUTES = %w[optimization_src_id optimization_dst_id updated_at].freeze

  belongs_to :optimization_src, class_name: "Optimization", optional: true
  belongs_to :optimization_dst, class_name: "Optimization", optional: true

  # Scopes based on optimization reservation state
  scope :available, -> { where(optimization_src_id: nil, optimization_dst_id: nil) }
  scope :reserved, -> { where.not(optimization_dst_id: nil) }
  scope :pending_creation, -> { where.not(optimization_src_id: nil) }

  # Scraps that physically exist in stock right now - available or reserved,
  # but not scraps a still-pending optimization would only create once
  # confirmed (optimization_src_id present). Use this instead of
  # Scrap.all/Scrap.count/Scrap.order anywhere scraps are listed, counted or
  # exported for a human (dashboard, inventory page, exports): showing a
  # pending-creation scrap would promise stock that doesn't exist yet.
  scope :existing, -> { where(optimization_src_id: nil) }

  # ref_number validation — assigned only on optimization confirm, so scraps
  # pending creation by a not-yet-confirmed optimization (optimization_src_id
  # present) don't have one yet.
  validates :ref_number, presence: true, unless: -> { optimization_src_id.present? }

  # Color validation
  validates :color, presence: true
  validates :color, inclusion: { in: ["INC", "STB", "GRS", "BRC", "BLS", "STG", "NTR"] }

  # Glass type validation
  validates :scrap_type, presence: true
  validates :scrap_type, inclusion: { in: ["LAM", "FLO", "COL"] }

  # Validations for width and height
  validates :height, presence: true, numericality: { greater_than: 0 }
  validates :width, presence: true, numericality: { greater_than: 0 }

  # Thickness validation
  validates :thickness, presence: true
  validates :thickness, inclusion: { in: [ "3+3", "4+4", "5+5", "5mm" ] }

  # A scrap reserved by an optimization (optimization_dst_id present) can
  # only have its optimization_* columns touched. Its physical attributes
  # (dimensions, color, etc.) must not change while it is reserved, and it
  # cannot be destroyed until it is released back to available stock.
  validate :prevent_edits_while_reserved, on: :update
  before_destroy :prevent_destroy_while_reserved

  private

  def prevent_edits_while_reserved
    return unless optimization_dst_id_was.present?

    disallowed_changes = changed.map(&:to_s) - ALWAYS_EDITABLE_ATTRIBUTES
    return if disallowed_changes.empty?

    errors.add(:base, "No se puede modificar un retazo reservado por una optimización pendiente")
  end

  def prevent_destroy_while_reserved
    return unless optimization_dst_id.present?

    errors.add(:base, "No se puede eliminar un retazo reservado por una optimización pendiente")
    throw :abort
  end
end
