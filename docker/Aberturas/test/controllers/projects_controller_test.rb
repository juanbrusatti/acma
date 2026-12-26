require 'test_helper'

class ProjectsControllerTest < ActionDispatch::IntegrationTest
  setup do
    # Create test projects with different statuses
    @project1 = projects(:one)  # Pending
    @project2 = projects(:completed_project)  # Terminado
    @project3 = Project.create!(
      name: "Proyecto en proceso",
      phone: "555123456",
      status: "En Proceso",
      description: "Proyecto que está en proceso",
      delivery_date: Date.tomorrow
    )
    
    # Create a project with a unique name for search testing
    @searchable_project = Project.create!(
      name: "Proyecto de búsqueda especial",
      phone: "555987654",
      status: "Pendiente",
      description: "Este proyecto es para probar la búsqueda",
      delivery_date: 1.week.from_now
    )
  end
  
  test "filters projects by status" do
    # Test filtering by 'Pendiente' status
    get projects_url, params: { status: "Pendiente" }
    assert_response :success
    
    # Should include pending projects
    assert_select 'table tbody tr', { count: 2 }  # One from fixture, one created in setup
    assert_match @project1.name, response.body
    assert_match @searchable_project.name, response.body
    
    # Should not include projects with other statuses
    assert_no_match @project2.name, response.body
    assert_no_match @project3.name, response.body
    
    # Test filtering by 'En Proceso' status
    get projects_url, params: { status: "En Proceso" }
    assert_response :success
    
    assert_select 'table tbody tr', { count: 1 }
    assert_match @project3.name, response.body
    
    # Test filtering by 'Terminado' status
    get projects_url, params: { status: "Terminado" }
    assert_response :success
    
    assert_select 'table tbody tr', { count: 1 }
    assert_match @project2.name, response.body
  end
  
  test "searches projects by name" do
    # Test searching by part of the name
    get projects_url, params: { search: "especial" }
    assert_response :success
    
    # Should include only the matching project
    assert_select 'table tbody tr', { count: 1 }
    assert_match @searchable_project.name, response.body
    
    # Test case-insensitive search
    get projects_url, params: { search: "ESPECIAL" }
    assert_response :success
    assert_select 'table tbody tr', { count: 1 }
    
    # Test search with no results
    get projects_url, params: { search: "proyecto que no existe" }
    assert_response :success
    # Should show the no results message in the table
    assert_select 'table tbody tr td', { text: "No se encontraron proyectos con los filtros aplicados." }
  end
  
  test "combines search and status filters" do
    # Create a project that would match both filters
    combined_project = Project.create!(
      name: "Proyecto especial en proceso",
      phone: "555111222",
      status: "En Proceso",
      description: "Este proyecto combina búsqueda y filtro",
      delivery_date: 2.days.from_now
    )
    
    # Test with both search and status filters
    get projects_url, params: { 
      search: "especial", 
      status: "En Proceso" 
    }
    
    assert_response :success
    
    # Should include only the project that matches both criteria
    assert_select 'table tbody tr', { count: 1 }
    assert_match combined_project.name, response.body
    assert_no_match @searchable_project.name, response.body
    assert_no_match @project1.name, response.body
    assert_no_match @project2.name, response.body
    assert_no_match @project3.name, response.body
  end
  
  test "filters by Pendiente de aceptación status and shows it selected in the dropdown" do
    optimization = Optimization.create!(status: "pendiente")
    awaiting = Project.create!(name: "Obra esperando confirmación", phone: "555000111", status: "Pendiente de aceptación", optimization_id: optimization.id)

    get projects_url, params: { status: "Pendiente de aceptación" }
    assert_response :success

    assert_match awaiting.name, response.body
    assert_no_match @project1.name, response.body
    assert_no_match @project2.name, response.body
    assert_no_match @project3.name, response.body

    assert_select "select#status option[selected=selected]", text: "Pendiente de aceptación"
  end

  test "optimization=none filters out projects that already have an optimization and finished projects" do
    unoptimized = Project.create!(name: "Obra sin optimizar nueva", phone: "555000222", status: "Pendiente")
    optimization = Optimization.create!(status: "pendiente")
    with_optimization = Project.create!(name: "Obra con optimización", phone: "555000333", status: "Pendiente de aceptación", optimization_id: optimization.id)
    completed_without_optimization = Project.create!(name: "Obra terminada sin optimización", phone: "555000444", status: "Terminado")

    get projects_url, params: { optimization: "none" }
    assert_response :success

    assert_match unoptimized.name, response.body
    # @project1 and @searchable_project (from setup) also have no optimization and aren't Terminado.
    assert_match @project1.name, response.body
    assert_match @searchable_project.name, response.body

    assert_no_match with_optimization.name, response.body
    assert_no_match completed_without_optimization.name, response.body
    # @project2 is Terminado with no optimization - also excluded.
    assert_no_match @project2.name, response.body
  end

  test "optimization=none combines correctly with the search filter" do
    matching = Project.create!(name: "Obra búsqueda combinada sin optimizar", phone: "555000555", status: "Pendiente")
    non_matching = Project.create!(name: "Otra obra sin optimizar", phone: "555000666", status: "Pendiente")

    get projects_url, params: { search: "búsqueda combinada", optimization: "none" }
    assert_response :success

    assert_select 'table tbody tr', { count: 1 }
    assert_match matching.name, response.body
    assert_no_match non_matching.name, response.body
  end

  test "optimization=none combines correctly with the status filter" do
    matching = Project.create!(name: "Obra en proceso sin optimizar", phone: "555000777", status: "En Proceso")
    optimization = Optimization.create!(status: "pendiente")
    non_matching_status = Project.create!(name: "Obra pendiente sin optimizar", phone: "555000888", status: "Pendiente")
    non_matching_optimized = Project.create!(name: "Obra en proceso optimizada", phone: "555000999", status: "En Proceso", optimization_id: optimization.id)

    get projects_url, params: { status: "En Proceso", optimization: "none" }
    assert_response :success

    assert_match matching.name, response.body
    assert_no_match non_matching_status.name, response.body
    assert_no_match non_matching_optimized.name, response.body
    # The @project3 fixture (En Proceso, no optimization) should also match.
    assert_match @project3.name, response.body
  end

  test "shows a clearable chip and preserves the optimization=none filter via a hidden field" do
    get projects_url, params: { optimization: "none" }
    assert_response :success

    assert_match "Sin optimizar", response.body
    assert_select "input[type=hidden][name=optimization][value=none]"
    assert_select "a", text: "Limpiar"
  end

  test "paginates results when there are many projects" do
    # Create enough projects to trigger pagination
    15.times do |i|
      Project.create!(
        name: "Project Pagination #{i}",
        phone: "555000#{i}",
        status: "Pendiente",
        description: "Project for testing pagination",
        delivery_date: 1.week.from_now
      )
    end
    
    # First page should have 10 items (default per_page)
    get projects_url
    assert_response :success
    assert_select 'table tbody tr', { count: 10 }
    
    # Second page should have the remaining items
    get projects_url, params: { page: 2 }
    assert_response :success
    # 4 from setup + 15 created - 10 on first page = 9 on second page
    assert_select 'table tbody tr', { count: 9 }
  end

  test "create with a blank phone re-renders the form without duplicating the field name in the message" do
    post projects_url, params: { project: { name: "Proyecto sin teléfono", phone: "" } }

    assert_response :unprocessable_entity
    assert_match "El teléfono no puede estar en blanco", response.body
    assert_no_match "Teléfono El teléfono", response.body
  end
end
