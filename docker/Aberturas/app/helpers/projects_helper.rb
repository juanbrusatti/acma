module ProjectsHelper
  # Método para mostrar la información de paginación
  def pagination_info(collection)
    if collection.total_pages > 0
      start_num = (collection.current_page - 1) * collection.per_page + 1
      end_num = [start_num + collection.per_page - 1, collection.total_entries].min
      "Mostrando #{start_num} - #{end_num} de #{collection.total_entries} proyectos"
    else
      "No se encontraron proyectos"
    end
  end

  def project_status_color(status)
    Project::STATUS_STYLES.dig(status, :text_color_class) || "text-gray-600"
  end

  def project_status_icon(status)
    Project::STATUS_STYLES.dig(status, :icon) ||
      "M9 12h6m-6 4h6m2 5H7a2 2 0 01-2-2V5a2 2 0 012-2h5.586a1 1 0 01.707.293l5.414 5.414a1 1 0 01.293.707V19a2 2 0 01-2 2z"
  end

  def projects_summary_text(count)
    "#{count} #{'proyecto'.pluralize(count)}"
  end

  def projects_completed_text(count)
    "#{count} completado#{'s' if count != 1} este mes"
  end

  def project_delivery_status(project)
    return "Sin fecha" unless project.delivery_date.present?

    if project.overdue?
      "Atrasado"
    elsif project.days_until_delivery&.positive?
      "En #{project.days_until_delivery} días"
    elsif project.days_until_delivery&.zero?
      "Hoy"
    else
      "Completado"
    end
  end

  def project_delivery_color(project)
    return "text-gray-500" unless project.delivery_date.present?

    if project.overdue?
      "text-red-600"
    elsif project.days_until_delivery&.positive?
      "text-blue-600"
    elsif project.days_until_delivery&.zero?
      "text-orange-600"
    else
      "text-green-600"
    end
  end

  def project_status_badge_html(status)
    render partial: "projects/partials/status_badge", locals: { status: status }, formats: [:html]
  end

  # Serialize project data for JSON responses
  def project_json_data(project)
    project.as_json(
      only: [:id, :name, :description, :status, :delivery_date], 
      include: { 
        glasscuttings: { only: [:id, :glass_type, :thickness, :color, :typology, :height, :width, :type_opening] } 
      }
    )
  end

  def pagination_info(collection)
    return "" unless collection.respond_to?(:current_page)
    
    start_item = (collection.current_page - 1) * collection.per_page + 1
    end_item = [start_item + collection.per_page - 1, collection.total_entries].min
    
    "Mostrando #{start_item} - #{end_item} de #{collection.total_entries} resultados"
  end
end
