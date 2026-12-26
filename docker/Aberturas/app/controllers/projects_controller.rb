class ProjectsController < ApplicationController
  include ScrapsHelper

  # Raised while building a pending optimization when stock/scraps that the
  # optimizer used are no longer available (concurrent reservation).
  class OptimizationUnavailableError < StandardError; end

  # Raised when confirming/cancelling an optimization that is not in the
  # expected state.
  class OptimizationStateError < StandardError; end

  def index
    @projects = Project.all

    # Filtrar por búsqueda de nombre
    if params[:search].present?
      search_pattern = "%#{params[:search]}%"
      @projects = @projects.where("name LIKE ?", search_pattern)
    end

    # Filtrar por estado
    if params[:status].present? && params[:status] != "Todos"
      @projects = @projects.where(status: params[:status])
    end

    # Filtrar por obras sin optimización (dashboard reminder card)
    if params[:optimization] == "none"
      @projects = @projects.without_optimization
    end

    @projects = @projects.order(created_at: :desc).paginate(page: params[:page], per_page: 10)
  end

  def new
    if params[:project_id].present?
      @project = Project.find(params[:project_id])
    else
      @project = Project.new
    end
  end

  def create
    # Si el proyecto ya existe, actualizar con DVHs y glasscuttings (botón "Guardar como presupuesto")
    if params[:id].present?
      @project = Project.find(params[:id])
      if @project.update(project_params)
        redirect_to projects_path, notice: "Proyecto guardado como presupuesto exitosamente."
      else
        render :new, status: :unprocessable_entity
      end
    else
      # Crear nuevo proyecto básico (botón "Crear proyecto y continuar")
      @project = Project.new(project_basic_params)

      if @project.save
        # Redirigir a la misma vista pero con el proyecto creado
        redirect_to new_project_path(project_id: @project.id), notice: "Proyecto creado exitosamente. Ahora puedes agregar DVHs y vidrios."
      else
        render :new, status: :unprocessable_entity
      end
    end
  end

  def show
    @project = Project.find(params[:id])
    @projects = Project.all.excluding(@project).where(date_of_optimization: nil, optimization_id: nil)

    if @project.optimization_id.present?
      @pending_optimization = Optimization.without_zip.find_by(id: @project.optimization_id, status: "pendiente")
    end
  end

  def edit
    @project = Project.find(params[:id])
  end

  def update
    @project = Project.find(params[:id])

    # Log the parameters for debugging
    Rails.logger.info "Update params: #{params[:project]}"
    Rails.logger.info "Glasscuttings attributes: #{params[:project][:glasscuttings_attributes]}"
    Rails.logger.info "DVHs attributes: #{params[:project][:dvhs_attributes]}"

    # "Pendiente de aceptación" is set exclusively by the optimization flow
    # (create_pending_optimization!, via update_all - never through this
    # action). Reject it here before touching anything else.
    if params[:project][:status] == Project::AWAITING_ACCEPTANCE
      @project.errors.add(:base, "El estado \"#{Project::AWAITING_ACCEPTANCE}\" lo asigna el sistema automáticamente al generar una optimización; no se puede seleccionar manualmente.")
      saved = false
    else
      @project.confirm_optimization_cancel = params[:confirm_optimization_cancel]
      @project.assign_attributes(project_params)

      if @project.pending_optimization? && @project.glass_change? && @project.confirm_optimization_cancel?
        # Glass is actually changing on a project with a pending optimization,
        # and the user explicitly confirmed cancelling it: cancel + save in a
        # single transaction, so a failed save rolls back the cancellation too.
        saved = false
        begin
          ActiveRecord::Base.transaction do
            cancel_optimization_for_project!(@project)
            saved = @project.save
            raise ActiveRecord::Rollback unless saved
          end
        rescue OptimizationStateError => e
          @project.errors.add(:base, e.message)
          saved = false
        end
      else
        saved = @project.save
      end
    end

    if saved
      Rails.logger.info "Project updated successfully"
      respond_to do |format|
        format.html { redirect_to projects_path, notice: "Proyecto actualizado exitosamente." }
        format.json {
          render json: {
            success: true,
            project: helpers.project_json_data(@project),
            status: @project.status
          }
        }
      end
    else
      Rails.logger.error "Project update failed: #{@project.errors.full_messages}"

      # Obtener mensajes de error traducidos
      error_messages = @project.errors.messages.map do |attribute, messages|
        # Si el mensaje ya está en español, usarlo tal cual, de lo contrario traducir el atributo
        if messages.first.is_a?(String) && messages.first.include?(' ')
          messages.first
        else
          attribute_name = @project.class.human_attribute_name(attribute)
          "#{attribute_name} #{messages.first}"
        end
      end

      respond_to do |format|
        format.html {
          redirect_to new_project_path(project_id: @project.id),
                      alert: error_messages.join(', ')
        }
        format.json {
          render json: { success: false, errors: error_messages },
                 status: :unprocessable_entity
        }
      end
    end
  end

  def destroy
    @project = Project.find(params[:id])

    if @project.pending_optimization?
      unless ActiveModel::Type::Boolean.new.cast(params[:confirm_optimization_cancel])
        redirect_to project_path(@project), alert: destroy_pending_optimization_warning(@project)
        return
      end

      begin
        ActiveRecord::Base.transaction do
          cancel_optimization_for_project!(@project)
          @project.destroy!
        end
      rescue OptimizationStateError => e
        redirect_to project_path(@project), alert: e.message
        return
      end
    else
      # No pending optimization to protect: a confirmed optimization's stock
      # was already consumed and is never touched on delete (see stage 4
      # design notes); a project with no optimization has nothing to cancel.
      @project.destroy
    end

    redirect_to projects_path, notice: "Proyecto eliminado exitosamente."
  end

  def pdf
    @project = Project.find(params[:id])
    respond_to do |format|
      format.pdf do
        response.headers['Content-Disposition'] = "attachment; filename=proyecto_#{@project.id}.pdf"
        render({ pdf: "proyecto_#{@project.id }_#{@project.name}", template: "projects/pdf" }.merge(helpers.pdf_main_options))
      end
      format.html { redirect_to project_path(@project) }
    end
  end

  def preview_pdf
    begin
      Rails.logger.info "=== Preview PDF - Usando precios del frontend ==="

      # Construir un objeto Project en memoria con los datos recibidos
      data = params.to_unsafe_h[:project] || {}
      Rails.logger.info "Datos recibidos: glasscuttings=#{data['glasscuttings_attributes']&.count || 0}, dvhs=#{data['dvhs_attributes']&.count || 0}"

      # Asegurar valores por defecto para campos obligatorios
      data['name'] ||= 'Proyecto sin nombre'
      data['description'] ||= ''
      data['phone'] ||= ''
      data['address'] ||= ''
      data['status'] ||= 'Pendiente'

      @project = Project.new(data)

      # NO recalcular precios - usar los enviados desde el frontend
      glasscuttings_total = 0.0
      dvhs_total = 0.0

      if @project.glasscuttings.present?
        @project.glasscuttings.each_with_index do |glass, index|
          # Usar el precio enviado desde el frontend, o 0 si no existe
          glass.price = glass.price.present? ? glass.price.to_f : 0.0
          glasscuttings_total += glass.price
          Rails.logger.info "Glasscutting #{index}: precio recibido #{glass.price}"
        end
      end

      if @project.dvhs.present?
        @project.dvhs.each_with_index do |dvh, index|
          # Usar el precio enviado desde el frontend, o 0 si no existe
          dvh.price = dvh.price.present? ? dvh.price.to_f : 0.0
          dvhs_total += dvh.price
          Rails.logger.info "DVH #{index}: precio recibido #{dvh.price}"
        end
      end

      # Calcular totales usando los precios enviados
      total = glasscuttings_total + dvhs_total
      iva = (total * 0.21).round(2)

      @project.define_singleton_method(:subtotal) { total }
      @project.define_singleton_method(:iva) { iva }
      @project.define_singleton_method(:total) { total + iva }

      Rails.logger.info "Totales: Glasscuttings=#{glasscuttings_total}, DVHs=#{dvhs_total}, Total=#{total}, IVA=#{iva}"

      respond_to do |format|
        format.pdf do
          response.headers['Content-Disposition'] = "attachment; filename=proyecto_preview.pdf"
          render({ pdf: "proyecto_preview", template: "projects/pdf" }.merge(helpers.pdf_preview_options))
        end
      end
    rescue => e
      Rails.logger.error "Error generando PDF preview: #{e.message}"
      Rails.logger.error e.backtrace.join("\n")
      respond_to do |format|
        format.pdf { render plain: "Error generando PDF: #{e.message}", status: 500 }
        format.html { render plain: "Error generando PDF: #{e.message}", status: 500 }

      end
    end
  end

  # Optimize the project using the python microservice
  def optimize
    @project = Project.find(params[:id])

    if @project.optimization_id.present?
      redirect_to project_path(@project), alert: "Este proyecto ya tiene una optimización pendiente o confirmada. No se puede volver a optimizar."
      return
    end

    # Recibir los IDs de proyectos seleccionados, descartando los que ya
    # tengan una optimización en curso (no se pueden volver a optimizar).
    project_ids = []
    skipped_project_names = []

    if params[:project_ids].present?
      requested_ids = params[:project_ids].split(',').map(&:to_i).uniq
      requested_ids.delete(@project.id)

      Project.where(id: requested_ids).each do |proj|
        if proj.optimization_id.present?
          skipped_project_names << proj.name
        else
          project_ids << proj.id
        end
      end
    end

    require 'net/http'
    optimizer_url = ENV.fetch('OPTIMIZER_URL', 'http://optimizer:8000/optimize')
    uri = URI.parse(optimizer_url)

    pieces_to_cut, stock = create_microservice_params(params[:stock], params[:scraps], params[:flo_lam], project_ids.presence)

    call_microservice_optimizer(uri, pieces_to_cut, stock)

    if @optimization_failed || @optimizer_result.blank? || @optimizer_zip_bytes.blank?
      redirect_to project_path(@project), alert: "Error al procesar la respuesta del optimizador. Intente nuevamente."
      return
    end

    begin
      create_pending_optimization!(@optimizer_result, @optimizer_zip_bytes, [ @project.id ] + project_ids)
    rescue OptimizationUnavailableError => e
      redirect_to project_path(@project), alert: e.message
      return
    end

    notice = "Optimización generada. Revísela y confírmela para actualizar el stock."
    if skipped_project_names.any?
      notice += " Se omitieron los siguientes proyectos por ya tener una optimización en curso: #{skipped_project_names.join(', ')}."
    end

    redirect_to confirm_optimization_project_path(@project), notice: notice
  end

  # View to confirm optimization results. Built entirely from the DB so a
  # pending optimization can be reviewed/confirmed at any later time.
  def confirm_optimization
    @project = Project.find(params[:id])

    if @project.optimization_id.blank?
      redirect_to project_path(@project), alert: "No hay datos de optimización disponibles."
      return
    end

    @optimization = Optimization.without_zip.find(@project.optimization_id)

    unless @optimization.status == "pendiente"
      redirect_to project_path(@project), alert: "Esta optimización ya fue procesada."
      return
    end

    @optimization_projects = Project.where(optimization_id: @optimization.id)
    @new_scraps = Scrap.where(optimization_src_id: @optimization.id)
    @consumed_scraps = Scrap.where(optimization_dst_id: @optimization.id)
    @plate_usages = OptimizationPlateUsage.where(optimization_id: @optimization.id).includes(:glassplate)
  end

  # Confirm a pending optimization: consumes reservations and updates stock.
  def accept_optimize
    @project = Project.find(params[:id])

    begin
      confirm_optimization_for_project!(@project)
    rescue OptimizationStateError => e
      redirect_to project_path(@project), alert: e.message
      return
    end

    redirect_to projects_path, notice: "Optimización aceptada y stock actualizado!!"
  end

  # Cancel a pending optimization process, releasing every reservation.
  def cancel_optimize
    @project = Project.find(params[:id])

    begin
      cancel_optimization_for_project!(@project)
    rescue OptimizationStateError => e
      redirect_to project_path(@project), alert: e.message
      return
    end

    redirect_to project_path(@project), notice: "Optimización cancelada."
  end

  def download_optimization_zip
    @project = Project.find(params[:id])

    if @project.optimization_id.blank?
      redirect_to project_path(@project), alert: "No hay datos de optimización disponibles....."
      return
    end

    optimization = Optimization.select(:id, :plans_zip).find(@project.optimization_id)

    if optimization.plans_zip.blank?
      redirect_to project_path(@project), alert: "No hay datos de optimización disponibles....."
      return
    end

    send_data optimization.plans_zip,
              type: "application/zip",
              disposition: "attachment",
              filename: "optimizacion_proyecto_#{@project.id}.zip"
  end

  # Recalcula los precios de los vidrios del proyecto usando los valores actuales en GlassPrice
  # Sólo actualiza la cotización si hay cambios en los precios de los vidrios (no toca insumos)
  def refresh_glass_prices
    @project = Project.find(params[:id])

    updated_items = 0
    errors = []

    # Actualizar glasscuttings individuales
    @project.glasscuttings.find_each do |cut|
      begin
        price_record = GlassPrice.find_by(glass_type: cut.glass_type, thickness: cut.thickness, color: cut.color)
        next if price_record.nil? || price_record.selling_price.blank?

        area_m2 = (cut.height.to_f / 1000.0) * (cut.width.to_f / 1000.0)
        new_price = (area_m2 * price_record.selling_price).round(2)

        if cut.price.to_f.round(2) != new_price
          cut.update(price: new_price)
          updated_items += 1
        end
      rescue => e
        Rails.logger.error "Error updating glasscutting price (id=#{cut.id}): #{e.message}"
        errors << "Glasscutting #{cut.id}: #{e.message}"
      end
    end

    # Actualizar DVHs (cada DVH incluye dos vidrios)
    @project.dvhs.find_each do |dvh|
      begin
        area_m2 = (dvh.height.to_f / 1000.0) * (dvh.width.to_f / 1000.0)

        price1 = GlassPrice.find_by(glass_type: dvh.glasscutting1_type, thickness: dvh.glasscutting1_thickness, color: dvh.glasscutting1_color)&.selling_price || 0.0
        price2 = GlassPrice.find_by(glass_type: dvh.glasscutting2_type, thickness: dvh.glasscutting2_thickness, color: dvh.glasscutting2_color)&.selling_price || 0.0

        innertube_total_price = AppConfig.calculate_innertube_total_price(dvh.innertube, 2 * ((dvh.height.to_f / 1000.0) + (dvh.width.to_f / 1000.0)))

        new_price = (area_m2 * (price1 + price2) + innertube_total_price).round(2)

        if dvh.price.to_f.round(2) != new_price
          dvh.update(price: new_price)
          updated_items += 1
        end
      rescue => e
        Rails.logger.error "Error updating dvh price (id=#{dvh.id}): #{e.message}"
        errors << "DVH #{dvh.id}: #{e.message}"
      end
    end

    # Si hubo cambios en los precios de vidrios, actualizar la cotización del proyecto
    if updated_items > 0
      # Recalcular subtotal como suma de vidrios + dvhs guardados ahora
      new_subtotal = @project.glasscuttings.sum("COALESCE(price,0)") + @project.dvhs.sum("COALESCE(price,0)")
      @project.update(price_without_iva: new_subtotal)
      notice = "Se actualizaron #{updated_items} ítems de vidrio y la cotización fue recalculada."
    else
      notice = "No se detectaron cambios en los precios de los vidrios."
    end

    if errors.any?
      redirect_to project_path(@project), alert: "Algunas líneas no pudieron actualizarse: #{errors.join('; ')}"
    else
      redirect_to project_path(@project), notice: notice
    end
  end

  def convertible_pieces
    project_ids = params[:project_ids].to_s.split(',').map(&:strip).reject(&:blank?)

    result = []

    project_ids.each do |project_id|
      begin
        project = Project.find(project_id)
        convertible = project.convertible_pieces

        if convertible.any?
          result << {
            project_id: project.id,
            project_name: project.name,
            pieces: convertible
          }
        end
      rescue ActiveRecord::RecordNotFound
        # Ignorar proyectos no encontrados
        next
      end
    end

    render json: result
  end

  private

  def create_microservice_params(stock_flag = false, scraps_flag = false, flo_lam_flag = false, project_ids = nil)
    pieces_to_cut = []
    glasscuttings = @project.glasscuttings
    dvhs = @project.dvhs

    # Other projects
    if project_ids.present?
    additional_projects = Project.includes(:glasscuttings, :dvhs).where(id: project_ids)
    additional_projects.each do |proj|
      glasscuttings += proj.glasscuttings
      dvhs += proj.dvhs
    end
  end

    # Convertir string params a boolean si es necesario
    stock_flag = stock_flag.to_s == 'true' || stock_flag == true
    scraps_flag = scraps_flag.to_s == 'true' || scraps_flag == true
    flo_lam_flag = flo_lam_flag.to_s == 'true' || flo_lam_flag == true

    # Analizo los glasscuting
    pieces_to_cut += glasscuttings.map do |cut|
      final_glass_type = cut.glass_type
      final_thickness = cut.thickness

      # Si la flag está activada y cumple las condiciones, convertir a LAM 3+3
      if flo_lam_flag && cut.glass_type == "FLO" && cut.thickness == "5mm" && cut.color == "INC" && cut.type_opening == "Aluminio"
        if (cut.width < 500 && cut.height < 1800) || (cut.width < 1800 && cut.height < 500)
          final_glass_type = "LAM"
          final_thickness = "3+3"
        end
      end

      # Crear el piece con los valores finales
      {
        id: cut.id,
        typology: cut.typology,
        width: cut.width,
        height: cut.height,
        innertube: '-',
        quantity: 1,
        color: cut.color,
        glass_type: final_glass_type,
        thickness: final_thickness,
        type_opening: cut.type_opening,
        class_cut: 'Simple',
        cardinal: '1/1',
        work: cut.project.name,
        id_work: cut.project.id,
        is_transformed: (final_glass_type != cut.glass_type || final_thickness != cut.thickness),
      }
    end

    pieces_to_cut += dvhs.flat_map do |dvh|
      # Analizo el primer vidrio
      glass1_type = dvh.glasscutting1_type
      glass1_thickness = dvh.glasscutting1_thickness

      if flo_lam_flag && dvh.glasscutting1_type == "FLO" && dvh.glasscutting1_thickness == "5mm" && dvh.glasscutting1_color == "INC" && dvh.type_opening == "Aluminio"
        if (dvh.width < 500 && dvh.height < 1800) || (dvh.width < 1800 && dvh.height < 500)
          glass1_type = "LAM"
          glass1_thickness = "3+3"
        end
      end

      glass2_type = dvh.glasscutting2_type
      glass2_thickness = dvh.glasscutting2_thickness

      if flo_lam_flag && dvh.glasscutting2_type == "FLO" && dvh.glasscutting2_thickness == "5mm" && dvh.glasscutting2_color == "INC" && dvh.type_opening == "Aluminio"
        if (dvh.width < 500 && dvh.height < 1800) || (dvh.width < 1800 && dvh.height < 500)
          glass2_type = "LAM"
          glass2_thickness = "3+3"
        end
      end

      # Creo los dos DVh
      [
        {
          id: dvh.id.to_s + "_1",
          typology: dvh.typology,
          width: dvh.width,
          height: dvh.height,
          innertube: dvh.innertube,
          quantity: 1,
          color: dvh.glasscutting1_color,
          glass_type: glass1_type,
          thickness: glass1_thickness,
          type_opening: dvh.type_opening,
          class_cut: 'DVH',
          cardinal: '1/2',
          work: dvh.project.name,
          id_work: dvh.project.id,
          is_transformed: (glass1_type != dvh.glasscutting1_type || glass1_thickness != dvh.glasscutting1_thickness)
        },
        {
          id:  dvh.id.to_s + "_2",
          typology: dvh.typology,
          width: dvh.width,
          height: dvh.height,
          innertube: dvh.innertube,
          quantity: 1,
          color: dvh.glasscutting2_color,
          glass_type: glass2_type,
          thickness: glass2_thickness,
          type_opening: dvh.type_opening,
          class_cut: 'DVH',
          cardinal: '2/2',
          work: dvh.project.name,
          id_work: dvh.project.id,
          is_transformed: (glass2_type != dvh.glasscutting2_type || glass2_thickness != dvh.glasscutting2_thickness)
        }
      ]
    end

    pieces_to_cut = pieces_to_cut.as_json

    stock = {}

    # Agregar glassplates si el flag está activado
    if stock_flag
        reserved_by_plate = OptimizationPlateUsage.joins(:optimization)
                                                   .where(optimizations: { status: "pendiente" })
                                                   .group(:glassplate_id)
                                                   .sum(:quantity)

        glassplates = Glassplate.all.sort_by { |gp| gp.width.to_f * gp.height.to_f }.filter_map do |gp|
        available = [ gp.quantity.to_f - reserved_by_plate.fetch(gp.id, 0), 0 ].max.to_i
        next if available.zero?

        gp.as_json.merge(
          color: gp.color,
          glass_type: gp.glass_type,
          thickness: gp.thickness,
          quantity: available
        )
      end
      stock[:glassplates] = glassplates
    end

    # Agregar scraps si el flag está activado
    if scraps_flag
      scraps = Scrap.available.map do |sc|
        sc.as_json.merge(
          color: sc.color,
          glass_type: sc.scrap_type,
          thickness: sc.thickness
        )
      end
      stock[:scraps] = scraps
    end

    return pieces_to_cut, stock
  end

  def call_microservice_optimizer(uri, pieces_to_cut, stock)
    http = Net::HTTP.new(uri.host, uri.port)
    http.read_timeout = 180
    req = Net::HTTP::Post.new(uri, { 'Content-Type' => 'application/json' })   # Server expects JSON in body
    req.body = { pieces_to_cut: pieces_to_cut, stock: stock }.to_json # Send as pieces_to_cut and stock in body

    response = http.request(req)

    # Manage the response from the optimizer
    manage_response(response)

  end

  def manage_response(response)
    if response.code.to_i == 200
      content_type = response["content-type"] || response["Content-Type"]
      body = response.body

      # When the microservice returns (JSON + ZIP), we keep both in memory
      # (@optimizer_result / @optimizer_zip_bytes) to be persisted into the
      # DB by create_pending_optimization! — nothing is written to disk.
      zip_bytes = nil
      json_text = nil

      parsed_ok = false

      # Try with MIME parser from 'mail' gem (available in Rails)
      begin
        require 'mail'
        raw_mime = "Content-Type: #{content_type}\r\nMIME-Version: 1.0\r\n\r\n#{body}"
        mail = Mail.read_from_string(raw_mime)
        if mail&.multipart?
          json_part = mail.parts.find { |p| p.mime_type&.include?('application/json') }
          zip_part  = mail.parts.find { |p| p.mime_type&.include?('application/zip') }
          json_text = json_part&.decoded
          zip_bytes = zip_part&.body&.decoded
          parsed_ok = true
        end
      rescue LoadError, StandardError => e
        Rails.logger.warn "Fallo parseo MIME con 'mail': #{e.class} #{e.message}."
      end

      # Fallback for manual parsing if MIME parser failed and content type indicates multipart
      if !parsed_ok && content_type&.include?('multipart')
        Rails.logger.info "manage_response: Intentando parseo manual del multipart"
        begin
          boundary_match = content_type.match(/boundary=([^\s;]+)/)
          if boundary_match
            boundary = boundary_match[1].gsub(/\A["']|["']\z/, '') # strip quotes
            parts = body.split("--#{boundary}")
            parts.each do |part|
              if part.include?('application/json')
                # Extract JSON body, removing headers and boundary markers
                json_body = part.split("\r\n\r\n", 2).last&.strip
                # Remove trailing boundary markers
                json_body = json_body&.sub(/\r?\n?--\z/, '')&.strip
                json_text = json_body if json_body.present?
              elsif part.include?('application/zip')
                zip_body = part.split("\r\n\r\n", 2).last
                if zip_body.present?
                  # Remove trailing boundary markers
                  zip_bytes = zip_body.sub(/\r?\n--\z/, '')
                end
              end
            end
            parsed_ok = json_text.present?
            Rails.logger.info "manage_response: Parseo manual #{parsed_ok ? 'exitoso' : 'fallido'}"
          end
        rescue => e
          Rails.logger.warn "Fallo parseo manual multipart: #{e.class} #{e.message}"
        end
      end

      # Persist the parsed JSON result for create_pending_optimization!
      begin
        @optimizer_result = json_text.present? ? JSON.parse(json_text) : nil
      rescue JSON::ParserError => e
        Rails.logger.warn "No se pudo parsear JSON de resumen: #{e.message}"
        @optimizer_result = nil
      end

      @optimizer_zip_bytes = zip_bytes
      @optimization_failed = @optimizer_result.nil? || @optimizer_zip_bytes.nil?

      return
    else
      Rails.logger.error "Optimizer failed: #{response.code} #{response.body[0..200]}"
      @optimization_failed = true
    end
  rescue => e
    Rails.logger.error "Optimizer request error: #{e.message}"
    @optimization_failed = true
  end

  # Builds the Optimization + reservations (scraps & glassplate usages) for a
  # successful optimizer response, in a single transaction. Locks every
  # glassplate and scrap involved and verifies they are still available
  # before reserving anything: if something is no longer available, the
  # whole thing is rolled back and the caller must ask the user to
  # re-optimize.
  def create_pending_optimization!(result, zip_bytes, project_ids)
    new_scraps_data = result['new_scraps'] || result[:new_scraps] || {}
    new_scraps_data = new_scraps_data.is_a?(Hash) ? new_scraps_data.values : Array(new_scraps_data)

    consumed_scrap_ids = Array(
      result['deleted_scrap'] || result['deleted_scraps'] || result[:deleted_scrap] || result[:deleted_scraps]
    ).map(&:to_i)

    plate_usage_counts = Array(result['deleted_stock'] || result[:deleted_stock]).map(&:to_i).tally

    ActiveRecord::Base.transaction do
      # Lock and verify glassplate availability first.
      plate_usage_counts.each do |glassplate_id, needed_qty|
        glassplate = Glassplate.lock.find_by(id: glassplate_id)
        if glassplate.nil? || glassplate.available_quantity < needed_qty
          raise OptimizationUnavailableError, "El stock utilizado ya no está disponible. Vuelva a optimizar."
        end
      end

      # Lock and verify the scraps the optimizer consumed are still free.
      scraps_to_consume = consumed_scrap_ids.map do |scrap_id|
        scrap = Scrap.lock.find_by(id: scrap_id)
        if scrap.nil? || scrap.optimization_src_id.present? || scrap.optimization_dst_id.present?
          raise OptimizationUnavailableError, "Alguno de los retazos utilizados ya no está disponible. Vuelva a optimizar."
        end
        scrap
      end

      optimization = Optimization.create!(status: "pendiente", plans_zip: zip_bytes)

      Project.where(id: project_ids).update_all(
        optimization_id: optimization.id,
        status: Project::AWAITING_ACCEPTANCE,
        updated_at: Time.current
      )

      new_scraps_data.each do |scrap_data|
        Scrap.create!(
          width: scrap_data['width'],
          height: scrap_data['height'],
          thickness: scrap_data['thickness'],
          scrap_type: scrap_data['glass_type'],
          color: scrap_data['color'],
          input_work: @project.name,
          optimization_src_id: optimization.id
        )
      end

      scraps_to_consume.each do |scrap|
        scrap.update!(optimization_dst_id: optimization.id)
      end

      plate_usage_counts.each do |glassplate_id, qty|
        OptimizationPlateUsage.create!(optimization: optimization, glassplate_id: glassplate_id, quantity: qty)
      end
    end
  end

  # Confirms a project's pending optimization: destroys the consumed scraps,
  # assigns ref_numbers to the newly created ones, decrements glassplate
  # quantities (never deleting the row) and marks the optimization/projects
  # as done. Everything happens with row locks inside a single transaction.
  def confirm_optimization_for_project!(project)
    optimization_id = project.optimization_id
    raise OptimizationStateError, "Este proyecto no tiene una optimización pendiente." if optimization_id.nil?

    ActiveRecord::Base.transaction do
      optimization = Optimization.without_zip.lock.find(optimization_id)
      unless optimization.status == "pendiente"
        raise OptimizationStateError, "Esta optimización ya fue procesada."
      end

      # Mark confirmed first so it stops counting as "pendiente" for any
      # reserved_quantity/available_quantity computation.
      optimization.update!(status: "confirmada")

      # Consumed scraps: bypass the reserved-scrap destroy protection by
      # explicitly clearing optimization_dst_id first, then destroy.
      Scrap.lock.where(optimization_dst_id: optimization.id).find_each do |scrap|
        scrap.update_columns(optimization_dst_id: nil)
        scrap.destroy!
      end

      # Newly created scraps: assign their permanent ref_number now and
      # release them from "pending creation" into available stock.
      Scrap.lock.where(optimization_src_id: optimization.id).find_each do |scrap|
        scrap.update!(
          ref_number: define_number_ref(scrap.scrap_type, scrap.thickness, scrap.color),
          optimization_src_id: nil
        )
      end

      # Decrement reserved glassplate quantities. The row is never destroyed,
      # even if it reaches zero.
      OptimizationPlateUsage.where(optimization_id: optimization.id).find_each do |usage|
        glassplate = Glassplate.lock.find(usage.glassplate_id)
        glassplate.update!(quantity: [ glassplate.quantity - usage.quantity, 0 ].max)
      end

      Project.where(optimization_id: optimization.id).update_all(
        status: Project::COMPLETED,
        date_of_optimization: Date.today,
        updated_at: Time.current
      )
    end
  end

  # Cancels a project's pending optimization, releasing every reservation:
  # discards the scraps it was about to create, frees the scraps it was
  # about to consume, deletes its plate usages and resets its projects.
  def cancel_optimization_for_project!(project)
    optimization_id = project.optimization_id
    raise OptimizationStateError, "Este proyecto no tiene una optimización pendiente." if optimization_id.nil?

    ActiveRecord::Base.transaction do
      optimization = Optimization.without_zip.lock.find(optimization_id)
      unless optimization.status == "pendiente"
        raise OptimizationStateError, "Solo se pueden cancelar optimizaciones pendientes."
      end

      Scrap.lock.where(optimization_src_id: optimization.id).destroy_all

      Scrap.lock.where(optimization_dst_id: optimization.id).find_each do |scrap|
        scrap.update!(optimization_dst_id: nil)
      end

      OptimizationPlateUsage.where(optimization_id: optimization.id).destroy_all

      optimization.update!(status: "cancelada")

      Project.where(optimization_id: optimization.id).update_all(
        status: Project::PENDING,
        optimization_id: nil,
        updated_at: Time.current
      )
    end
  end

  # Warning shown (and required to be confirmed via confirm_optimization_cancel)
  # before deleting a project whose optimization is still pending: deleting it
  # cancels the whole optimization, including every other project it was
  # batched with.
  def destroy_pending_optimization_warning(project)
    message = "Si elimina esta obra, la optimización que está pendiente de aceptación se va a cancelar y los retazos/planchas utilizados van a ser devueltos al stock."
    other_names = project.co_optimized_project_names
    if other_names.any?
      message += " Tenga en cuenta que las obras #{other_names.join(', ')} estaban optimizadas en conjunto con esta obra, por lo tanto esas optimizaciones también se van a cancelar y deberá volver a optimizar."
    end
    message
  end

  def delete_used_scraps(used_scraps_data)
    for scrap_data in used_scraps_data
      scrap = Scrap.find_by(id: scrap_data)
      scrap.destroy if scrap
    end
  end

  # The optimizer lists a plate row id once per plate it used ("Plancha_<id>_<n>"),
  # so a row with quantity 10 and one plate used comes back once. Discount only
  # what was used; never destroy the row, even when quantity reaches 0.
  def delete_used_stock(used_stock_data)
    Array(used_stock_data).map(&:to_s).tally.each do |plate_id, used|
      glassplate = Glassplate.find_by(id: plate_id)
      next unless glassplate

      glassplate.with_lock do
        remaining = [ glassplate.quantity.to_i - used, 0 ].max
        glassplate.update!(quantity: remaining)
      end
    end
  end

  def project_basic_params
    params.require(:project).permit(:name, :phone, :address, :delivery_date, :description, :status)
  end

  def project_params
    # First get the basic parameters
    permitted = params.require(:project).permit(
      :name,
      :phone,
      :address,
      :delivery_date,
      :description,
      :status,
      :price,
      :price_without_iva,
      glasscuttings_attributes: [ :id, :glass_type, :thickness, :height, :width, :color, :typology, :type_opening, :price ],
      dvhs_attributes: [
        :id,
        :innertube,
        :typology,
        :height,
        :width,
        :type_opening,
        :glasscutting1_type,
        :glasscutting1_thickness,
        :glasscutting1_color,
        :glasscutting2_type,
        :glasscutting2_thickness,
        :glasscutting2_color,
        :price
      ]
    )

    # Handle glasscuttings_attributes manually
    if params[:project][:glasscuttings_attributes].present?
      glasscuttings_attrs = {}
      params[:project][:glasscuttings_attributes].each do |key, value|
        glasscuttings_attrs[key] = value.permit(
          :id, :_destroy, :glass_type, :thickness, :height, :width,
          :color, :typology, :price, :type_opening
        ) if value.is_a?(ActionController::Parameters)
      end
      permitted[:glasscuttings_attributes] = glasscuttings_attrs
    end

    # Handle dvhs_attributes manually
    if params[:project][:dvhs_attributes].present?
      dvhs_attrs = {}
      params[:project][:dvhs_attributes].each do |key, value|
        dvhs_attrs[key] = value.permit(
          :id, :_destroy, :innertube, :typology, :height, :width, :type_opening,
          :glasscutting1_type, :glasscutting1_thickness, :glasscutting1_color,
          :glasscutting2_type, :glasscutting2_thickness, :glasscutting2_color, :price
        ) if value.is_a?(ActionController::Parameters)
      end
      permitted[:dvhs_attributes] = dvhs_attrs
    end

    permitted
  end
end
