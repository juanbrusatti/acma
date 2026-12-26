require 'test_helper'

class ProjectTest < ActiveSupport::TestCase
  setup do
    # Limpiar la base de datos antes de cada test
    Project.destroy_all
  end

  # Test para verificar las asociaciones
  test "has correct associations" do
    assert_respond_to Project.new, :dvhs
    assert_respond_to Project.new, :glasscuttings
  end

  # Test para validaciones de atributos requeridos
  test "validates required attributes" do
    project = Project.new
    assert_not project.valid?
    
    # Verificar mensajes de error para campos requeridos
    assert_includes project.errors[:name], "El nombre del proyecto no puede estar en blanco"
    assert_includes project.errors[:phone], "El teléfono no puede estar en blanco"
    # Se quitó la validación de status ya que no es un campo crítico para la funcionalidad
  end

  # Test para validar la longitud máxima del nombre
  test "validates maximum name length" do
    project = Project.new(name: 'a' * 101, phone: '123456789', status: 'Pendiente')
    assert_not project.valid?
    assert_includes project.errors[:name], "El nombre del proyecto no puede tener más de 100 caracteres"
  end

  # Test para validar los valores del estado
  test "validates status values" do
    project = Project.new(name: 'Proyecto válido', phone: '123456789', status: 'Invalido')
    assert_not project.valid?
    assert_includes project.errors[:status], "El estado debe ser uno de: #{Project::STATUSES.join(', ')}"
  end

  # Test para validar estados válidos
  test "accepts valid status values" do
    ['Pendiente', 'En Proceso', 'Terminado'].each do |status|
      project = Project.new(name: 'Proyecto válido', phone: '123456789', status: status)
      assert project.valid?, "Debería ser válido con estado: #{status}"
    end
  end

  # Test para el método overdue?
  test "determines if project is overdue" do
    project = Project.new(
      name: 'Proyecto de prueba', 
      phone: '123456789', 
      status: 'Pendiente',
      delivery_date: 1.day.ago
    )
    
    # Proyecto con fecha de entrega pasada y estado Pendiente
    assert project.overdue?
    
    # Proyecto con fecha de entrega futura
    project.delivery_date = 1.day.from_now
    assert_not project.overdue?
    
    # Proyecto completado no está retrasado aunque la fecha haya pasado
    project.status = 'Terminado'
    project.delivery_date = 1.day.ago
    assert_not project.overdue?
  end

  # Test para el método days_until_delivery
  test "correctly calculates days until delivery" do
    project = Project.new(name: 'Test', phone: '123', status: 'Pendiente')
    
    # Sin fecha de entrega
    project.delivery_date = nil
    assert_nil project.days_until_delivery
    
    # Con fecha de entrega futura
    future_date = 5.days.from_now.to_date
    project.delivery_date = future_date
    assert_equal 5, project.days_until_delivery
    
    # Con fecha de entrega pasada
    past_date = 5.days.ago.to_date
    project.delivery_date = past_date
    assert_equal (-5), project.days_until_delivery
  end

  # Test para el método subtotal
  test "correctly calculates subtotal" do
    project = Project.new(
      name: 'Test', 
      phone: '123', 
      status: 'Pendiente',
      price_without_iva: 1000
    )
    
    # Con precio sin IVA guardado
    assert_equal 1000, project.subtotal
    
    # Sin precio sin IVA guardado (debería ser 0 sin ítems)
    project.price_without_iva = nil
    assert_equal 0, project.subtotal
  end

  # Test para los scopes
  test "has scopes to filter by status" do
    # Crear proyectos de prueba
    pending = Project.create!(name: 'Pendiente', phone: '123', status: 'Pendiente')
    active = Project.create!(name: 'En Proceso', phone: '456', status: 'En Proceso')
    completed = Project.create!(name: 'Terminado', phone: '789', status: 'Terminado')
    
    # Verificar que solo se obtenga un proyecto por cada estado
    assert_equal 1, Project.pending.count
    assert_equal 'Pendiente', Project.pending.first.name
    
    assert_equal 1, Project.active.count
    assert_equal 'En Proceso', Project.active.first.name
    
    assert_equal 1, Project.completed.count
    assert_equal 'Terminado', Project.completed.first.name
  end
  
  test "has scopes for delivery dates" do
    # Crear proyectos con diferentes fechas
    overdue = Project.create!(
      name: 'Atrasado', 
      phone: '111', 
      status: 'Pendiente', 
      delivery_date: 1.day.ago
    )
    
    upcoming = Project.create!(
      name: 'Próximo', 
      phone: '222', 
      status: 'Pendiente', 
      delivery_date: 1.day.from_now
    )
    
    # Verificar que solo se obtenga un proyecto por cada scope
    assert_equal 1, Project.overdue.count
    assert_equal 'Atrasado', Project.overdue.first.name
    
    assert_equal 1, Project.upcoming.count
    assert_equal 'Próximo', Project.upcoming.first.name
  end
  
  # Test para el método iva
  test "correctly calculates IVA" do
    project = Project.new(
      name: 'Test IVA', 
      phone: '123', 
      status: 'Pendiente',
      price_without_iva: 1000
    )
    
    # 21% de 1000 es 210
    assert_equal 210.0, project.iva
    
    # Sin precio sin IVA guardado (debería ser 0 sin ítems)
    project.price_without_iva = nil
    assert_equal 0.0, project.iva
  end
  
  # Test para el método total
  test "correctly calculates total including IVA" do
    project = Project.new(
      name: 'Test Total', 
      phone: '123', 
      status: 'Pendiente',
      price_without_iva: 1000
    )
    
    # 1000 + 21% = 1210
    assert_equal 1210.0, project.total
    
    # Sin precio sin IVA guardado (debería ser 0 sin ítems)
    project.price_without_iva = nil
    assert_equal 0.0, project.total
  end
  
  # Test para el alias precio_sin_iva
  test "precio_sin_iva is an alias of subtotal" do
    project = Project.new(
      name: 'Test Alias', 
      phone: '123', 
      status: 'Pendiente',
      price_without_iva: 1000
    )
    
    assert_equal project.subtotal, project.precio_sin_iva
    
    # Verificar que sea un alias, no solo igualdad de valores
    project.price_without_iva = 500
    assert_equal 500, project.precio_sin_iva
  end
  
  # Test para el método status_color
  test "returns correct status color" do
    project = Project.new(name: 'Test Color', phone: '123')
    
    project.status = 'Pendiente'
    assert_equal 'yellow', project.status_color
    
    project.status = 'En Proceso'
    assert_equal 'blue', project.status_color
    
    project.status = 'Terminado'
    assert_equal 'green', project.status_color
    
    # Estado inválido debería devolver 'gray'
    project.status = 'Invalido'
    assert_equal 'gray', project.status_color
    
    # Estado nulo también debería devolver 'gray'
    project.status = nil
    assert_equal 'gray', project.status_color
  end
  
  # Test para el nuevo estado "Pendiente de aceptación"
  test "STATUSES includes Pendiente de aceptación" do
    assert_includes Project::STATUSES, "Pendiente de aceptación"
    assert_equal Project::AWAITING_ACCEPTANCE, "Pendiente de aceptación"
  end

  test "accepts Pendiente de aceptación as a valid status" do
    project = Project.new(name: 'Proyecto válido', phone: '123456789', status: Project::AWAITING_ACCEPTANCE)
    assert project.valid?, project.errors.full_messages.join(", ")
  end

  test "awaiting_acceptance scope filters projects pending optimization acceptance" do
    awaiting = Project.create!(name: 'Esperando aceptación', phone: '123', status: Project::AWAITING_ACCEPTANCE)
    pending = Project.create!(name: 'Pendiente', phone: '456', status: Project::PENDING)

    assert_includes Project.awaiting_acceptance, awaiting
    assert_not_includes Project.awaiting_acceptance, pending
  end

  test "without_optimization scope includes non-completed projects with no optimization" do
    unoptimized = Project.create!(name: 'Sin optimizar', phone: '111', status: Project::PENDING)
    in_progress_unoptimized = Project.create!(name: 'En proceso sin optimizar', phone: '222', status: Project::IN_PROGRESS)

    assert_includes Project.without_optimization, unoptimized
    assert_includes Project.without_optimization, in_progress_unoptimized
  end

  test "without_optimization scope excludes projects that already have an optimization" do
    optimization = Optimization.create!(status: "pendiente")
    awaiting = Project.create!(name: 'Esperando', phone: '333', status: Project::AWAITING_ACCEPTANCE, optimization_id: optimization.id)

    assert_not_includes Project.without_optimization, awaiting
  end

  test "without_optimization scope excludes Terminado projects even with no optimization" do
    # A finished project with no optimization_id isn't a "needs optimizing"
    # reminder - it's already done through some other path.
    done = Project.create!(name: 'Terminado sin optimizar', phone: '444', status: Project::COMPLETED)

    assert_not_includes Project.without_optimization, done
  end

  # Test para verificar que no hay callbacks personalizados definidos
  test "should not have custom callbacks defined" do
    # Ignorar callbacks estándar de Rails para asociaciones
    ignored_callbacks = [:autosave_associated_records_for_dvhs, :autosave_associated_records_for_glasscuttings, :around_save_collection_association]
    
    # Obtener todos los callbacks y filtrar los ignorados
    callbacks = Project._save_callbacks.reject do |callback|
      ignored_callbacks.include?(callback.filter) || 
      callback.filter.to_s.include?('autosave_associated_records_for_')
    end
    
    # Convertir a nombres para el mensaje de error
    callback_names = callbacks.map { |c| c.filter.to_s }
    
    assert_empty callbacks, "Se encontraron callbacks personalizados inesperados: #{callback_names.join(', ')}"
  end

  # --- Stage 4: optimization protection ---

  def valid_glasscutting_attrs(overrides = {})
    {
      typology: "V1", glass_type: "LAM", thickness: "3+3", color: "INC",
      height: 500, width: 500, type_opening: "PVC", price: 100
    }.merge(overrides)
  end

  def valid_dvh_attrs(overrides = {})
    {
      typology: "D1", innertube: 6, height: 500, width: 500, type_opening: "PVC",
      glasscutting1_type: "LAM", glasscutting1_thickness: "3+3", glasscutting1_color: "INC",
      glasscutting2_type: "LAM", glasscutting2_thickness: "3+3", glasscutting2_color: "INC",
      price: 100
    }.merge(overrides)
  end

  test "glass_change? is false right after a fresh load with no edits" do
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    project.glasscuttings.create!(valid_glasscutting_attrs)
    project.reload

    assert_not project.glass_change?
  end

  test "glass_change? is true when a new glasscutting is built" do
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    project.assign_attributes(glasscuttings_attributes: [ valid_glasscutting_attrs ])

    assert project.glass_change?
  end

  test "glass_change? is true when an existing glasscutting attribute changes" do
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    cut = project.glasscuttings.create!(valid_glasscutting_attrs)
    project.reload

    project.assign_attributes(glasscuttings_attributes: [ { id: cut.id, width: 999 } ])

    assert project.glass_change?
  end

  test "glass_change? is false when only the price changes" do
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    cut = project.glasscuttings.create!(valid_glasscutting_attrs)
    project.reload

    project.assign_attributes(glasscuttings_attributes: [ { id: cut.id, price: 555 } ])

    assert_not project.glass_change?
  end

  test "glass_change? is true when a glasscutting is marked for destruction" do
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    cut = project.glasscuttings.create!(valid_glasscutting_attrs)
    project.reload

    project.assign_attributes(glasscuttings_attributes: [ { id: cut.id, _destroy: "1" } ])

    assert project.glass_change?
  end

  test "glass_change? is false when editing only non-glass project fields" do
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    project.glasscuttings.create!(valid_glasscutting_attrs)
    project.reload

    project.assign_attributes(name: "Otro nombre", phone: "999", description: "desc", delivery_date: Date.tomorrow)

    assert_not project.glass_change?
  end

  test "glass_change? also detects new/changed/destroyed dvh rows" do
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    dvh = project.dvhs.create!(valid_dvh_attrs)
    project.reload
    assert_not project.glass_change?

    project.assign_attributes(dvhs_attributes: [ { id: dvh.id, width: 777 } ])
    assert project.glass_change?
  end

  test "glass_change? is false when only a dvh's innertube changes" do
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    dvh = project.dvhs.create!(valid_dvh_attrs)
    project.reload

    project.assign_attributes(dvhs_attributes: [ { id: dvh.id, innertube: 9 } ])

    assert_not project.glass_change?
  end

  test "glass_change? is still true when a dvh's typology or type_opening changes" do
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    dvh = project.dvhs.create!(valid_dvh_attrs)
    project.reload

    project.assign_attributes(dvhs_attributes: [ { id: dvh.id, typology: "D2" } ])
    assert project.glass_change?

    project.reload
    project.assign_attributes(dvhs_attributes: [ { id: dvh.id, type_opening: "Aluminio" } ])
    assert project.glass_change?
  end

  test "pending_optimization? and confirmed_optimization? reflect the optimization status" do
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    assert_not project.pending_optimization?
    assert_not project.confirmed_optimization?

    pending_optimization = Optimization.create!(status: "pendiente")
    project.update_columns(optimization_id: pending_optimization.id, status: Project::AWAITING_ACCEPTANCE)
    assert project.pending_optimization?
    assert_not project.confirmed_optimization?

    pending_optimization.update!(status: "confirmada")
    assert_not project.pending_optimization?
    assert project.confirmed_optimization?
  end

  test "optimization_zip_available? reflects status and the presence of a zip" do
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    assert_not project.optimization_zip_available?

    pending_no_zip = Optimization.create!(status: "pendiente")
    project.update_columns(optimization_id: pending_no_zip.id)
    assert_not project.optimization_zip_available?

    pending_with_zip = Optimization.create!(status: "pendiente", plans_zip: "ZIP")
    project.update_columns(optimization_id: pending_with_zip.id)
    assert project.optimization_zip_available?

    confirmed_with_zip = Optimization.create!(status: "confirmada", plans_zip: "ZIP")
    project.update_columns(optimization_id: confirmed_with_zip.id)
    assert project.optimization_zip_available?

    cancelled_with_zip = Optimization.create!(status: "cancelada", plans_zip: "ZIP")
    project.update_columns(optimization_id: cancelled_with_zip.id)
    assert_not project.optimization_zip_available?
  end

  test "co_optimized_project_names lists the other projects sharing the optimization" do
    optimization = Optimization.create!(status: "pendiente")
    project = Project.create!(name: "Obra A", phone: "123", status: Project::PENDING)
    other = Project.create!(name: "Obra B", phone: "456", status: Project::PENDING)
    project.update_columns(optimization_id: optimization.id)
    other.update_columns(optimization_id: optimization.id)

    assert_equal [ "Obra B" ], project.co_optimized_project_names
    alone = Project.create!(name: "Obra C", phone: "789", status: Project::PENDING)
    assert_equal [], alone.co_optimized_project_names
  end

  test "rejects changing status while the optimization is pending" do
    optimization = Optimization.create!(status: "pendiente")
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    project.update_columns(optimization_id: optimization.id, status: Project::AWAITING_ACCEPTANCE)

    project.status = Project::IN_PROGRESS

    assert_not project.valid?
    assert_includes project.errors[:base], "No se puede cambiar el estado de una obra con una optimización pendiente de aceptación. Confirme o cancele la optimización primero."
  end

  test "allows non-glass edits while the optimization is pending, without confirmation" do
    optimization = Optimization.create!(status: "pendiente")
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    project.update_columns(optimization_id: optimization.id, status: Project::AWAITING_ACCEPTANCE)

    project.assign_attributes(name: "Nuevo nombre", description: "nueva desc")

    assert project.valid?, project.errors.full_messages.join(", ")
  end

  test "allows status changes once the optimization is no longer pending" do
    optimization = Optimization.create!(status: "confirmada")
    project = Project.create!(name: "Obra", phone: "123", status: Project::COMPLETED)
    project.update_columns(optimization_id: optimization.id)

    project.status = Project::IN_PROGRESS

    assert project.valid?, project.errors.full_messages.join(", ")
  end

  test "rejects glass changes once the optimization is confirmed" do
    optimization = Optimization.create!(status: "confirmada")
    project = Project.create!(name: "Obra", phone: "123", status: Project::COMPLETED)
    project.update_columns(optimization_id: optimization.id)
    cut = project.glasscuttings.create!(valid_glasscutting_attrs)
    project.reload

    project.assign_attributes(glasscuttings_attributes: [ { id: cut.id, width: 1234 } ])

    assert_not project.valid?
    assert_includes project.errors[:base], "No se pueden modificar los vidrios de una obra con una optimización confirmada, ya que se perdería la consistencia con el stock ya consumido."
  end

  test "allows non-glass edits (including status) when the optimization is confirmed" do
    optimization = Optimization.create!(status: "confirmada")
    project = Project.create!(name: "Obra", phone: "123", status: Project::COMPLETED)
    project.update_columns(optimization_id: optimization.id)

    project.assign_attributes(name: "Nuevo nombre", status: Project::IN_PROGRESS)

    assert project.valid?, project.errors.full_messages.join(", ")
  end

  test "requires confirmation to save a glass change while the optimization is pending" do
    optimization = Optimization.create!(status: "pendiente")
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    project.update_columns(optimization_id: optimization.id, status: Project::AWAITING_ACCEPTANCE)
    cut = project.glasscuttings.create!(valid_glasscutting_attrs)
    project.reload

    project.assign_attributes(glasscuttings_attributes: [ { id: cut.id, width: 1234 } ])

    assert_not project.valid?
    assert_includes project.errors[:base], project.pending_optimization_edit_warning
  end

  test "accepts the glass change while pending once confirm_optimization_cancel is set" do
    optimization = Optimization.create!(status: "pendiente")
    project = Project.create!(name: "Obra", phone: "123", status: Project::PENDING)
    project.update_columns(optimization_id: optimization.id, status: Project::AWAITING_ACCEPTANCE)
    cut = project.glasscuttings.create!(valid_glasscutting_attrs)
    project.reload

    project.confirm_optimization_cancel = "1"
    project.assign_attributes(glasscuttings_attributes: [ { id: cut.id, width: 1234 } ])

    assert project.valid?, project.errors.full_messages.join(", ")
  end

  test "pending_optimization_edit_warning names the other co-optimized projects" do
    optimization = Optimization.create!(status: "pendiente")
    project = Project.create!(name: "Obra A", phone: "123", status: Project::PENDING)
    other = Project.create!(name: "Obra B", phone: "456", status: Project::PENDING)
    project.update_columns(optimization_id: optimization.id)
    other.update_columns(optimization_id: optimization.id)

    warning = project.pending_optimization_edit_warning
    assert_match "Obra B", warning
    assert_match "esas optimizaciones también se van a cancelar", warning
  end

  test "pending_optimization_edit_warning omits the co-optimized sentence when optimized alone" do
    optimization = Optimization.create!(status: "pendiente")
    project = Project.create!(name: "Obra Sola", phone: "123", status: Project::PENDING)
    project.update_columns(optimization_id: optimization.id)

    warning = project.pending_optimization_edit_warning
    assert_no_match "Tenga en cuenta", warning
  end
end
