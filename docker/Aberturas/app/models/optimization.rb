class Optimization < ApplicationRecord
  STATUSES = %w[pendiente confirmada cancelada].freeze

  has_many :projects, dependent: :nullify
  has_many :optimization_plate_usages, dependent: :destroy

  validates :status, presence: true, inclusion: { in: STATUSES }

  scope :pending, -> { where(status: "pendiente") }
  scope :confirmed, -> { where(status: "confirmada") }

  # Excludes the plans_zip binary column, which should never be loaded
  # implicitly in list/index queries.
  scope :without_zip, -> { select(column_names - [ "plans_zip" ]) }
end
