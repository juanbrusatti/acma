class Project < ApplicationRecord
  # Status constants (single source of truth for status literals and their presentation)
  PENDING = "Pendiente"
  IN_PROGRESS = "En Proceso"
  AWAITING_ACCEPTANCE = "Pendiente de aceptación"
  COMPLETED = "Terminado"

  STATUSES = [PENDING, IN_PROGRESS, AWAITING_ACCEPTANCE, COMPLETED].freeze

  # Statuses a human can pick from manual selectors (status dropdown on the
  # show page, etc). AWAITING_ACCEPTANCE is system-managed only: it's set by
  # the optimization flow (see ProjectsController#create_pending_optimization!)
  # and must never appear as a manual option. It still belongs to STATUSES
  # (used for validation, the index filter and styling).
  MANUALLY_SELECTABLE_STATUSES = [PENDING, IN_PROGRESS, COMPLETED].freeze

  # Glasscutting/Dvh attributes that don't count as a "glass change" for
  # optimization-protection purposes (see #glass_change?). Price is
  # recalculated independently of what was actually cut; innertube (DVH
  # camera) doesn't affect what glass was cut either.
  GLASS_CHANGE_IGNORED_ATTRIBUTES = %w[price innertube].freeze

  # Presentation config per status: color name, badge classes (with/without border),
  # text color class and icon path, consumed by Project#status_color, ProjectsHelper,
  # DashboardHelper::STATUS_BADGE_CLASSES and the status_badge partial.
  STATUS_STYLES = {
    PENDING => {
      color: "yellow",
      text_color_class: "text-yellow-600",
      badge_class: "bg-yellow-100 text-yellow-700",
      dashboard_badge_class: "bg-yellow-100 text-yellow-700 border-yellow-200",
      icon: "M12 8v4l3 3m6-3a9 9 0 11-18 0 9 9 0 0118 0z"
    },
    IN_PROGRESS => {
      color: "blue",
      text_color_class: "text-blue-600",
      badge_class: "bg-blue-100 text-blue-700",
      dashboard_badge_class: "bg-blue-100 text-blue-700 border-blue-200",
      icon: "M12 2v4 M12 18v4 M4.93 4.93l2.83 2.83 M16.24 16.24l2.83 2.83 M2 12h4 M18 12h4 M4.93 19.07l2.83-2.83 M16.24 7.76l2.83-2.83"
    },
    AWAITING_ACCEPTANCE => {
      color: "orange",
      text_color_class: "text-orange-600",
      badge_class: "bg-orange-100 text-orange-700",
      dashboard_badge_class: "bg-orange-100 text-orange-700 border-orange-200",
      icon: "M12 8v4l3 3m6-3a9 9 0 11-18 0 9 9 0 0118 0z"
    },
    COMPLETED => {
      color: "green",
      text_color_class: "text-green-600",
      badge_class: "bg-green-100 text-green-700",
      dashboard_badge_class: "bg-green-100 text-green-700 border-green-200",
      icon: "M22 11.08V12a10 10 0 1 1-5.93-9.14 M22,4 12,14.01 9,11.01"
    }
  }.freeze

  # Associations
  has_many :dvhs, dependent: :destroy
  has_many :glasscuttings, dependent: :destroy
  belongs_to :optimization, optional: true

  # Nested attributes for form handling
  accepts_nested_attributes_for :glasscuttings, allow_destroy: true
  accepts_nested_attributes_for :dvhs, allow_destroy: true

  # Request-scoped flag (not persisted): set by ProjectsController#update when
  # the submitted form explicitly confirms cancelling the project's pending
  # optimization in order to proceed with a glass edit. See
  # #require_confirmation_for_glass_change_while_pending.
  attr_accessor :confirm_optimization_cancel

  def confirm_optimization_cancel?
    ActiveModel::Type::Boolean.new.cast(confirm_optimization_cancel)
  end

  # Validations. Messages are full sentences on their own (views render
  # error.message directly, not full_message, to avoid duplicating the
  # attribute name - see app/views/projects/new.html.erb).
  validates :name, presence: { message: "El nombre del proyecto no puede estar en blanco" }, length: { maximum: 100, message: "El nombre del proyecto no puede tener más de %{count} caracteres" }
  validates :phone, presence: { message: "El teléfono no puede estar en blanco" }
  validates :status, presence: { message: "El estado no puede estar en blanco" }, inclusion: {
    in: STATUSES,
    message: "El estado debe ser uno de: #{STATUSES.join(', ')}"
  }
  # validates :delivery_date, presence: true, comparison: { greater_than: -> { Date.current } }, if: -> { status == "Pendiente" }

  # Stage 4 protection rules (see .kb/decisions/optimization-pending-system-design.md):
  # editing/deleting a project must not silently desync it from its
  # optimization's reserved stock. Manually forcing status to
  # AWAITING_ACCEPTANCE is rejected at the controller level instead (the
  # model itself allows that status value - see test/models/project_test.rb).
  validate :lock_status_while_optimization_pending
  validate :lock_glass_while_optimization_confirmed
  validate :require_confirmation_for_glass_change_while_pending

  # Scopes for filtering projects by status and dates
  scope :active, -> { where(status: IN_PROGRESS) }
  scope :completed, -> { where(status: COMPLETED) }
  scope :pending, -> { where(status: PENDING) }
  scope :awaiting_acceptance, -> { where(status: AWAITING_ACCEPTANCE) }
  scope :overdue, -> { where("delivery_date < ?", Date.current) }
  scope :upcoming, -> { where("delivery_date >= ?", Date.current) }

  # Projects that still need to be optimized: no optimization attached yet
  # and not already finished (a Terminado project with no optimization_id
  # just means it was completed through some other path and isn't a
  # pending reminder). Used by the "N obras sin optimizar" dashboard card.
  scope :without_optimization, -> { where(optimization_id: nil).where.not(status: COMPLETED) }

  # Instance methods

  # True when this project's optimization (if any) is still "pendiente"
  # (reserved but not confirmed). Queries the Optimization row fresh every
  # time (never memoized) because within a single request this can flip
  # mid-flight - e.g. ProjectsController#update cancels the optimization
  # and then saves the same Project instance.
  def pending_optimization?
    optimization_status == "pendiente"
  end

  # True when this project's optimization has already been confirmed:
  # stock was consumed, so the glass that was cut can no longer be edited
  # without losing consistency with what's already deducted from stock.
  def confirmed_optimization?
    optimization_status == "confirmada"
  end

  # Whether this project's optimization has a ZIP of plans ready to download,
  # pending or confirmed (never queries the plans_zip blob itself).
  def optimization_zip_available?
    return false if optimization_id.blank?
    Optimization.where(id: optimization_id, status: %w[pendiente confirmada]).where.not(plans_zip: nil).exists?
  end

  # Names of the other projects that share this project's optimization
  # (i.e. were optimized together in the same batch). Empty when this
  # project has no optimization or was optimized alone.
  def co_optimized_project_names
    return [] if optimization_id.blank?
    self.class.where(optimization_id: optimization_id).where.not(id: id).pluck(:name)
  end

  # Warning shown (in the edit form banner and the JS pre-submit confirm
  # dialog) and used as the validation error when a glass edit on a pending
  # optimization isn't confirmed. Names every other project batched into the
  # same optimization, since cancelling it cancels all of them.
  def pending_optimization_edit_warning
    message = "Si desea modificar la obra, la optimización que está pendiente de aceptación se va a cancelar y los retazos/planchas utilizados van a ser devueltos al stock."
    other_names = co_optimized_project_names
    if other_names.any?
      message += " Tenga en cuenta que las obras #{other_names.join(', ')} estaban optimizadas en conjunto con esta obra, por lo tanto esas optimizaciones también se van a cancelar y deberá volver a optimizar."
    end
    message
  end

  # Warning shown (and required to be confirmed via confirm_optimization_cancel)
  # before deleting a project whose optimization is still pending: deleting it
  # cancels the whole optimization, including every other project it was
  # batched with.
  def pending_optimization_delete_warning
    message = "Si elimina esta obra, la optimización que está pendiente de aceptación se va a cancelar y los retazos/planchas utilizados van a ser devueltos al stock."
    other_names = co_optimized_project_names
    if other_names.any?
      message += " Tenga en cuenta que las obras #{other_names.join(', ')} estaban optimizadas en conjunto con esta obra, por lo tanto esas optimizaciones también se van a cancelar y deberá volver a optimizar."
    end
    message
  end

  # Whether the in-memory glasscuttings/dvhs state - after assign_attributes,
  # before save - differs from what's persisted in a way that matters for
  # stock consistency: a new row, a row marked for destruction, or any
  # attribute change other than price (see GLASS_CHANGE_IGNORED_ATTRIBUTES).
  def glass_change?
    (glasscuttings.to_a + dvhs.to_a).any? do |record|
      record.new_record? || record.marked_for_destruction? || glass_record_changed?(record)
    end
  end

  # Check if project is overdue (delivery date passed and not completed)
  def overdue?
    delivery_date.present? && delivery_date < Date.current && status != COMPLETED
  end

  # Calculate days until delivery date
  def days_until_delivery
    return nil unless delivery_date.present?
    (delivery_date - Date.current).to_i
  end

  # Calculate subtotal (use saved price_without_iva or fallback to calculation)
  def subtotal
    # If we have a saved price without IVA, use it directly
    return price_without_iva if price_without_iva.present?

    # Fallback calculation - handle nil prices gracefully
    glasscutting_total = glasscuttings.sum { |g| g.price || 0 }
    dvh_total = dvhs.sum { |d| d.price || 0 }
    glasscutting_total + dvh_total
  end

  # Calculate IVA (21% of subtotal)
  def iva
    subtotal * 0.21
  end

  # Calculate total including IVA
  def total
    subtotal + iva
  end

  # Alias methods for clarity
  def precio_sin_iva
    subtotal
  end

  # Return color class for status display in views
  def status_color
    STATUS_STYLES.dig(status, :color) || "gray"
  end

  # Return pieces that can be converted from FLO to LAM
  # Conditions: FLO, 5mm, INC, Aluminio, less than 1800x500
  def convertible_pieces
    result = []

    # Search glasscuttings that meet the conditions
    glasscuttings.each do |cut|
      if is_convertible?(cut.glass_type, cut.thickness, cut.color, cut.type_opening, cut.width, cut.height)
        result << {
          type: 'glasscutting',
          id: cut.id,
          typology: cut.typology,
          width: cut.width,
          height: cut.height,
          glass_type: cut.glass_type,
          thickness: cut.thickness,
          color: cut.color,
          type_opening: cut.type_opening
        }
      end
    end

    # Search DVHs that have at least one glass that meets the conditions
    dvhs.each do |dvh|
      # Check first glass of the DVH
      glass1_convertible = is_convertible?(
        dvh.glasscutting1_type,
        dvh.glasscutting1_thickness,
        dvh.glasscutting1_color,
        dvh.type_opening,
        dvh.width,
        dvh.height
      )

      # Check second glass of the DVH
      glass2_convertible = is_convertible?(
        dvh.glasscutting2_type,
        dvh.glasscutting2_thickness,
        dvh.glasscutting2_color,
        dvh.type_opening,
        dvh.width,
        dvh.height
      )

      # If at least one of the glasses is convertible, add the DVH
      if glass1_convertible || glass2_convertible
        result << {
          type: 'dvh',
          id: dvh.id,
          typology: dvh.typology,
          width: dvh.width,
          height: dvh.height,
          glass1_type: dvh.glasscutting1_type,
          glass1_thickness: dvh.glasscutting1_thickness,
          glass1_color: dvh.glasscutting1_color,
          glass2_type: dvh.glasscutting2_type,
          glass2_thickness: dvh.glasscutting2_thickness,
          glass2_color: dvh.glasscutting2_color,
          type_opening: dvh.type_opening,
          glass1_convertible: glass1_convertible,
          glass2_convertible: glass2_convertible
        }
      end
    end

    result
  end

  private

  # Checks if a glass meets the conditions to be convertible from FLO to LAM
  def is_convertible?(glass_type, thickness, color, type_opening, width, height)
    # Must be FLO, 5mm, INC, Aluminio
    return false unless glass_type == "FLO"
    return false unless thickness == "5mm"
    return false unless color == "INC"
    return false unless type_opening == "Aluminio"

    # Measurements must be less than 1800x500 (in any orientation)
    (width < 1800 && height < 500) || (width < 500 && height < 1800)
  end

  # Current status of this project's optimization, or nil when it has none.
  # Always queried fresh (see #pending_optimization?). Uses Optimization's
  # without_zip scope so the (potentially large) plans_zip blob is never
  # loaded just to read a status column.
  def optimization_status
    return nil if optimization_id.blank?
    Optimization.without_zip.where(id: optimization_id).pick(:status)
  end

  def glass_record_changed?(record)
    (record.changed - GLASS_CHANGE_IGNORED_ATTRIBUTES).any?
  end

  # An existing project's status cannot be changed manually while its
  # optimization is still pending - it must stay in that status until the
  # optimization is confirmed or cancelled. Skipped for new records so
  # creating/seeding a project directly in this state (system flows,
  # fixtures, tests) is unaffected.
  def lock_status_while_optimization_pending
    return if new_record?
    return unless status_changed? && pending_optimization?

    errors.add(:base, "No se puede cambiar el estado de una obra con una optimización pendiente de aceptación. Confirme o cancele la optimización primero.")
  end

  # Once an optimization is confirmed, the stock it consumed is already
  # deducted - editing the glass afterwards would desync the obra from what
  # was actually cut. Non-glass fields (name, phone, status, etc.) remain
  # editable.
  def lock_glass_while_optimization_confirmed
    return unless confirmed_optimization? && glass_change?

    errors.add(:base, "No se pueden modificar los vidrios de una obra con una optimización confirmada, ya que se perdería la consistencia con el stock ya consumido.")
  end

  # Editing the glass of a project with a pending optimization cancels that
  # optimization (and releases its reservations), so it requires explicit
  # confirmation (ProjectsController#update sets #confirm_optimization_cancel
  # from the confirm_optimization_cancel param before assigning attributes).
  def require_confirmation_for_glass_change_while_pending
    return unless pending_optimization? && glass_change? && !confirm_optimization_cancel?

    errors.add(:base, pending_optimization_edit_warning)
  end

end
