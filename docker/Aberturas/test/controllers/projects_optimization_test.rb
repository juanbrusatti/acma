require 'test_helper'
require 'minitest/mock'

# Covers the pending-optimization flow wired into ProjectsController:
# optimize -> confirm_optimization (review) -> accept_optimize (confirm) / cancel_optimize,
# plus download_optimization_zip and the related view gating.
#
# The optimizer microservice is an external HTTP call (Net::HTTP), so it is
# replaced here with a fake object returned by `Net::HTTP.new` for the
# duration of each request. No real network call is ever made.
class ProjectsOptimizationTest < ActionDispatch::IntegrationTest
  BOUNDARY = "TEST_BOUNDARY_123"

  # Stands in for the Net::HTTP instance built in
  # ProjectsController#call_microservice_optimizer. Records the request it
  # was asked to perform so specs can inspect the payload sent to the
  # optimizer.
  class FakeOptimizerHttp
    attr_accessor :read_timeout
    attr_reader :last_request

    def initialize(response)
      @response = response
    end

    def request(req)
      @last_request = req
      @response
    end
  end

  FakeOptimizerResponse = Struct.new(:code, :body, :content_type) do
    def [](key)
      content_type if key.to_s.downcase == "content-type"
    end
  end

  def build_multipart_response(payload, zip_bytes)
    json_text = payload.to_json
    body = +""
    body << "--#{BOUNDARY}\r\n"
    body << "Content-Type: application/json\r\n\r\n"
    body << json_text
    body << "\r\n--#{BOUNDARY}\r\n"
    body << "Content-Type: application/zip\r\n\r\n"
    body << zip_bytes
    body << "\r\n--#{BOUNDARY}--\r\n"

    FakeOptimizerResponse.new("200", body, "multipart/mixed; boundary=#{BOUNDARY}")
  end

  # Runs the given block with Net::HTTP.new stubbed to return a fake HTTP
  # client that replies with `payload`/`zip_bytes` as a multipart/mixed
  # response. Returns the fake client so the caller can inspect
  # `fake_http.last_request` afterwards.
  def with_stubbed_optimizer(payload, zip_bytes: "FAKE_ZIP_CONTENT")
    response = build_multipart_response(payload, zip_bytes)
    fake_http = FakeOptimizerHttp.new(response)
    Net::HTTP.stub(:new, fake_http) { yield }
    fake_http
  end

  def optimizer_payload(new_scraps: {}, deleted_scrap: [], deleted_stock: [])
    { "new_scraps" => new_scraps, "deleted_scrap" => deleted_scrap, "deleted_stock" => deleted_stock }
  end

  # Deliberately uses a color/type/thickness combo not present in
  # test/fixtures/scraps.yml, so define_number_ref's lookup (scoped by
  # scrap_type/thickness/color) never mixes with unrelated fixture rows.
  def build_scrap(attrs = {})
    Scrap.create!({
      ref_number: rand(1..100_000),
      input_work: "OBRA TEST", scrap_type: "LAM", thickness: "5+5", color: "STB",
      width: 100, height: 100
    }.merge(attrs))
  end

  def build_glassplate(attrs = {})
    Glassplate.create!({
      glass_type: "LAM", thickness: "3+3", color: "INC", width: 100, height: 100, quantity: 10
    }.merge(attrs))
  end

  def build_project(attrs = {})
    Project.create!({
      name: "Proyecto Optimización #{SecureRandom.hex(4)}", phone: "123456789", status: Project::PENDING
    }.merge(attrs))
  end

  def build_glasscutting(project, attrs = {})
    project.glasscuttings.create!({
      typology: "V1", glass_type: "LAM", thickness: "3+3", color: "INC",
      height: 500, width: 500, type_opening: "PVC", price: 100
    }.merge(attrs))
  end

  def build_dvh(project, attrs = {})
    project.dvhs.create!({
      typology: "D1", innertube: 6, height: 500, width: 500, type_opening: "PVC",
      glasscutting1_type: "LAM", glasscutting1_thickness: "3+3", glasscutting1_color: "INC",
      glasscutting2_type: "LAM", glasscutting2_thickness: "3+3", glasscutting2_color: "INC",
      price: 100
    }.merge(attrs))
  end

  setup do
    @project = build_project
  end

  # --- optimize ---

  test "optimize creates a pending Optimization with the zip stored and moves the project to Pendiente de aceptación" do
    consumed = build_scrap
    plate = build_glassplate(quantity: 10)

    payload = optimizer_payload(
      new_scraps: { "0" => { "width" => 50, "height" => 60, "thickness" => "3+3", "glass_type" => "LAM", "color" => "INC" } },
      deleted_scrap: [ consumed.id ],
      deleted_stock: [ plate.id, plate.id ]
    )

    assert_difference("Optimization.count", 1) do
      with_stubbed_optimizer(payload, zip_bytes: "ZIP_BYTES_1") do
        post optimize_project_url(@project)
      end
    end

    optimization = Optimization.order(:id).last
    assert_equal "pendiente", optimization.status
    assert_equal "ZIP_BYTES_1", optimization.plans_zip

    @project.reload
    assert_equal Project::AWAITING_ACCEPTANCE, @project.status
    assert_equal optimization.id, @project.optimization_id

    new_scrap = Scrap.find_by(optimization_src_id: optimization.id)
    assert new_scrap.present?
    assert_nil new_scrap.ref_number

    consumed.reload
    assert_equal optimization.id, consumed.optimization_dst_id

    usage = OptimizationPlateUsage.find_by(optimization_id: optimization.id, glassplate_id: plate.id)
    assert_equal 2, usage.quantity

    # Stock is only touched at confirm time, never while pending.
    assert_equal 10, plate.reload.quantity

    assert_redirected_to confirm_optimization_project_path(@project)
  end

  test "optimize assigns the optimization to every project passed via project_ids" do
    other = build_project
    payload = optimizer_payload

    with_stubbed_optimizer(payload) do
      post optimize_project_url(@project), params: { project_ids: other.id.to_s }
    end

    optimization = Optimization.order(:id).last
    @project.reload
    other.reload

    assert_equal optimization.id, @project.optimization_id
    assert_equal optimization.id, other.optimization_id
    assert_equal Project::AWAITING_ACCEPTANCE, other.status
  end

  test "optimize payload excludes reserved scraps and discounts reserved glassplate quantity" do
    available_scrap = build_scrap(ref_number: 1)
    other_optimization = Optimization.create!(status: "pendiente")
    reserved_scrap = build_scrap(ref_number: 2, optimization_dst_id: other_optimization.id)

    partially_reserved_plate = build_glassplate(quantity: 10)
    OptimizationPlateUsage.create!(optimization: other_optimization, glassplate: partially_reserved_plate, quantity: 4)

    fully_reserved_plate = build_glassplate(quantity: 3)
    OptimizationPlateUsage.create!(optimization: other_optimization, glassplate: fully_reserved_plate, quantity: 3)

    payload = optimizer_payload

    fake_http = with_stubbed_optimizer(payload) do
      post optimize_project_url(@project), params: { stock: "true", scraps: "true" }
    end

    sent_body = JSON.parse(fake_http.last_request.body)
    sent_scrap_ids = sent_body["stock"]["scraps"].map { |s| s["id"] }
    sent_plate_ids = sent_body["stock"]["glassplates"].map { |g| g["id"] }
    sent_plate_quantities = sent_body["stock"]["glassplates"].to_h { |g| [ g["id"], g["quantity"] ] }

    assert_includes sent_scrap_ids, available_scrap.id
    assert_not_includes sent_scrap_ids, reserved_scrap.id

    assert_includes sent_plate_ids, partially_reserved_plate.id
    assert_equal 6, sent_plate_quantities[partially_reserved_plate.id]
    assert_not_includes sent_plate_ids, fully_reserved_plate.id
  end

  test "optimize is blocked for a project that already has an optimization" do
    optimization = Optimization.create!(status: "pendiente")
    @project.update_columns(optimization_id: optimization.id, status: Project::AWAITING_ACCEPTANCE)

    assert_no_difference("Optimization.count") do
      post optimize_project_url(@project)
    end

    assert_redirected_to project_path(@project)
    assert_match "ya tiene una optimización", flash[:alert]
  end

  test "optimize batch skips projects that already have an optimization and names them in the notice" do
    other_optimization = Optimization.create!(status: "pendiente")
    already_optimized = build_project(name: "Ya optimizado", optimization_id: other_optimization.id, status: Project::AWAITING_ACCEPTANCE)
    fresh = build_project

    payload = optimizer_payload

    with_stubbed_optimizer(payload) do
      post optimize_project_url(@project), params: { project_ids: "#{already_optimized.id},#{fresh.id}" }
    end

    assert_match "Ya optimizado", flash[:notice]

    optimization = Optimization.order(:id).last
    @project.reload
    fresh.reload
    already_optimized.reload

    assert_equal optimization.id, @project.optimization_id
    assert_equal optimization.id, fresh.optimization_id
    assert_equal other_optimization.id, already_optimized.optimization_id
  end

  test "optimize aborts atomically when a consumed scrap is no longer available" do
    already_reserved_elsewhere = Optimization.create!(status: "pendiente")
    scrap = build_scrap(optimization_dst_id: already_reserved_elsewhere.id)

    payload = optimizer_payload(deleted_scrap: [ scrap.id ])

    assert_no_difference([ "Optimization.count", "OptimizationPlateUsage.count" ]) do
      with_stubbed_optimizer(payload) do
        post optimize_project_url(@project)
      end
    end

    assert_redirected_to project_path(@project)
    assert_match "ya no está disponible", flash[:alert]

    @project.reload
    assert_nil @project.optimization_id
    assert_equal Project::PENDING, @project.status
    assert_equal already_reserved_elsewhere.id, scrap.reload.optimization_dst_id
  end

  test "optimize aborts atomically when plate availability is too low" do
    other_optimization = Optimization.create!(status: "pendiente")
    plate = build_glassplate(quantity: 5)
    OptimizationPlateUsage.create!(optimization: other_optimization, glassplate: plate, quantity: 5)

    payload = optimizer_payload(deleted_stock: [ plate.id ])

    assert_no_difference([ "Optimization.count", "OptimizationPlateUsage.count" ]) do
      with_stubbed_optimizer(payload) do
        post optimize_project_url(@project)
      end
    end

    assert_redirected_to project_path(@project)
    assert_match "ya no está disponible", flash[:alert]

    @project.reload
    assert_nil @project.optimization_id
    assert_equal 5, plate.reload.quantity
    assert_equal 1, OptimizationPlateUsage.where(optimization_id: other_optimization.id).count
  end

  # --- confirm_optimization (review page) ---

  test "confirm_optimization renders the review page for a pending optimization" do
    optimization = Optimization.create!(status: "pendiente")
    @project.update_columns(optimization_id: optimization.id, status: Project::AWAITING_ACCEPTANCE)
    Scrap.create!(width: 50, height: 60, thickness: "5+5", scrap_type: "LAM", color: "STB", optimization_src_id: optimization.id)
    consumed = build_scrap
    consumed.update_columns(optimization_dst_id: optimization.id)
    plate = build_glassplate
    OptimizationPlateUsage.create!(optimization: optimization, glassplate: plate, quantity: 1)

    get confirm_optimization_project_url(@project)

    assert_response :success
    assert_match @project.name, response.body
    assert_select "form[action=?][method=post]", cancel_optimize_project_path(@project)
    assert_select "a[href=?]", cancel_optimize_project_path(@project), false
    assert_select "a[href=?]", project_path(@project), text: "Dejar pendiente"
    assert_match "puede confirmarla más tarde", response.body
  end

  test "confirm_optimization redirects when the project has no optimization" do
    get confirm_optimization_project_url(@project)

    assert_redirected_to project_path(@project)
    assert_equal "No hay datos de optimización disponibles.", flash[:alert]
  end

  test "confirm_optimization redirects when the optimization is not pending" do
    optimization = Optimization.create!(status: "confirmada")
    @project.update_columns(optimization_id: optimization.id)

    get confirm_optimization_project_url(@project)

    assert_redirected_to project_path(@project)
    assert_equal "Esta optimización ya fue procesada.", flash[:alert]
  end

  # --- accept_optimize (confirm) ---

  def setup_pending_optimization(plate_quantity: 10, usage_quantity: 3)
    optimization = Optimization.create!(status: "pendiente")
    @project.update_columns(optimization_id: optimization.id, status: Project::AWAITING_ACCEPTANCE)

    new_scrap = Scrap.create!(width: 50, height: 60, thickness: "5+5", scrap_type: "LAM", color: "STB", optimization_src_id: optimization.id)
    consumed_scrap = build_scrap
    consumed_scrap.update_columns(optimization_dst_id: optimization.id)
    plate = build_glassplate(quantity: plate_quantity)
    usage = OptimizationPlateUsage.create!(optimization: optimization, glassplate: plate, quantity: usage_quantity)

    { optimization: optimization, new_scrap: new_scrap, consumed_scrap: consumed_scrap, plate: plate, usage: usage }
  end

  # Confirming a pending optimization whose new scrap is the very first scrap
  # ever created for its scrap_type/thickness/color combination must assign
  # ref_number 1. ScrapsHelper#define_number_ref (app/helpers/scraps_helper.rb)
  # looks up the highest ref_number among scraps of that combo while ignoring
  # scraps without one yet (pending creation), so the new scrap itself -
  # persisted with ref_number: nil right before this call - never confuses
  # the lookup.
  test "confirming a scrap of a brand-new type/thickness/color combo assigns ref_number 1" do
    optimization = Optimization.create!(status: "pendiente")
    @project.update_columns(optimization_id: optimization.id, status: Project::AWAITING_ACCEPTANCE)
    # NTR/4+4/COL is not used by any other scrap in this test run (no fixture
    # and no other test in this file creates it), so this is genuinely the
    # first scrap ever of this combination.
    new_scrap = Scrap.create!(width: 30, height: 40, thickness: "4+4", scrap_type: "COL", color: "NTR", optimization_src_id: optimization.id)

    post accept_optimize_project_url(@project)

    new_scrap.reload
    assert_equal 1, new_scrap.ref_number
    assert_nil new_scrap.optimization_src_id
  end

  test "confirming two new scraps of the same brand-new combo assigns consecutive ref_numbers" do
    optimization = Optimization.create!(status: "pendiente")
    @project.update_columns(optimization_id: optimization.id, status: Project::AWAITING_ACCEPTANCE)
    # BLS/5mm/FLO is not used by any other scrap in this test run, so both
    # scraps below are new to this combination.
    first_scrap = Scrap.create!(width: 30, height: 40, thickness: "5mm", scrap_type: "FLO", color: "BLS", optimization_src_id: optimization.id)
    second_scrap = Scrap.create!(width: 35, height: 45, thickness: "5mm", scrap_type: "FLO", color: "BLS", optimization_src_id: optimization.id)

    post accept_optimize_project_url(@project)

    first_scrap.reload
    second_scrap.reload
    assert_nil first_scrap.optimization_src_id
    assert_nil second_scrap.optimization_src_id
    assert_equal [ 1, 2 ], [ first_scrap.ref_number, second_scrap.ref_number ].sort
    assert_not_equal first_scrap.ref_number, second_scrap.ref_number
  end

  test "accept_optimize confirms: decrements stock, destroys consumed scraps, assigns ref_numbers, finishes projects" do
    setup = setup_pending_optimization(plate_quantity: 10, usage_quantity: 3)

    post accept_optimize_project_url(@project)

    assert_redirected_to projects_path

    assert_equal 7, setup[:plate].reload.quantity
    assert Glassplate.exists?(setup[:plate].id)

    assert_not Scrap.exists?(setup[:consumed_scrap].id)

    setup[:new_scrap].reload
    assert setup[:new_scrap].ref_number.present?
    assert_nil setup[:new_scrap].optimization_src_id

    assert_equal "confirmada", setup[:optimization].reload.status

    @project.reload
    assert_equal Project::COMPLETED, @project.status
    assert_equal Date.today, @project.date_of_optimization
  end

  test "accept_optimize confirms every project tied to the same optimization" do
    setup = setup_pending_optimization
    other = build_project(optimization_id: setup[:optimization].id, status: Project::AWAITING_ACCEPTANCE)

    post accept_optimize_project_url(@project)

    assert_equal Project::COMPLETED, other.reload.status
    assert_equal Date.today, other.date_of_optimization
  end

  test "accept_optimize rejects confirming a non-pending optimization and makes no changes" do
    optimization = Optimization.create!(status: "cancelada")
    plate = build_glassplate(quantity: 10)
    @project.update_columns(optimization_id: optimization.id)

    post accept_optimize_project_url(@project)

    assert_redirected_to project_path(@project)
    assert_equal "Esta optimización ya fue procesada.", flash[:alert]
    assert_equal 10, plate.reload.quantity
    assert_equal "cancelada", optimization.reload.status
  end

  test "accept_optimize twice does not double-decrement stock" do
    setup = setup_pending_optimization(plate_quantity: 10, usage_quantity: 3)

    post accept_optimize_project_url(@project)
    assert_equal 7, setup[:plate].reload.quantity

    post accept_optimize_project_url(@project)

    assert_redirected_to project_path(@project)
    assert_equal "Esta optimización ya fue procesada.", flash[:alert]
    assert_equal 7, setup[:plate].reload.quantity
  end

  # --- cancel_optimize ---

  test "cancel_optimize releases every reservation and the project becomes optimizable again" do
    setup = setup_pending_optimization

    post cancel_optimize_project_url(@project)

    assert_redirected_to project_path(@project)

    assert_not Scrap.exists?(setup[:new_scrap].id)

    setup[:consumed_scrap].reload
    assert_nil setup[:consumed_scrap].optimization_dst_id

    assert_equal 0, OptimizationPlateUsage.where(optimization_id: setup[:optimization].id).count
    assert_equal "cancelada", setup[:optimization].reload.status

    @project.reload
    assert_equal Project::PENDING, @project.status
    assert_nil @project.optimization_id

    # Stock was never touched by the pending optimization in the first place.
    assert_equal 10, setup[:plate].reload.quantity

    payload = optimizer_payload
    assert_difference("Optimization.count", 1) do
      with_stubbed_optimizer(payload) { post optimize_project_url(@project) }
    end
  end

  test "cancel_optimize rejects cancelling a non-pending optimization" do
    optimization = Optimization.create!(status: "confirmada")
    @project.update_columns(optimization_id: optimization.id)

    post cancel_optimize_project_url(@project)

    assert_redirected_to project_path(@project)
    assert_equal "Solo se pueden cancelar optimizaciones pendientes.", flash[:alert]
    assert_equal "confirmada", optimization.reload.status
  end

  test "cancel_optimize no longer responds to GET" do
    setup_pending_optimization

    get cancel_optimize_project_url(@project)

    assert_response :not_found
  end

  # --- download_optimization_zip ---

  test "download_optimization_zip returns the stored bytes with a zip content type" do
    optimization = Optimization.create!(status: "pendiente", plans_zip: "ZIP_FILE_CONTENTS")
    @project.update_columns(optimization_id: optimization.id)

    get download_optimization_zip_project_url(@project)

    assert_response :success
    assert_equal "ZIP_FILE_CONTENTS", response.body
    assert_includes response.content_type, "application/zip"
  end

  test "download_optimization_zip also works for a confirmed optimization" do
    optimization = Optimization.create!(status: "confirmada", plans_zip: "ZIP_FILE_CONTENTS")
    @project.update_columns(optimization_id: optimization.id, status: Project::COMPLETED)

    get download_optimization_zip_project_url(@project)

    assert_response :success
    assert_equal "ZIP_FILE_CONTENTS", response.body
  end

  test "show renders the download link for a pending optimization with a zip" do
    optimization = Optimization.create!(status: "pendiente", plans_zip: "ZIP_FILE_CONTENTS")
    @project.update_columns(optimization_id: optimization.id, status: Project::AWAITING_ACCEPTANCE)

    get project_url(@project)

    assert_response :success
    assert_select "a[href=?]", download_optimization_zip_project_path(@project)
  end

  test "show renders the download link for a confirmed optimization with a zip" do
    optimization = Optimization.create!(status: "confirmada", plans_zip: "ZIP_FILE_CONTENTS")
    @project.update_columns(optimization_id: optimization.id, status: Project::COMPLETED)

    get project_url(@project)

    assert_response :success
    assert_select "a[href=?]", download_optimization_zip_project_path(@project)
  end

  test "show omits the download link when there is no optimization" do
    get project_url(@project)

    assert_response :success
    assert_select "a[href=?]", download_optimization_zip_project_path(@project), false
  end

  test "download_optimization_zip redirects when there is no optimization data" do
    get download_optimization_zip_project_url(@project)

    assert_redirected_to project_path(@project)
  end

  # --- show page gating ---

  test "show renders the pending optimization link only when the optimization is pending" do
    optimization = Optimization.create!(status: "pendiente")
    @project.update_columns(optimization_id: optimization.id, status: Project::AWAITING_ACCEPTANCE)

    get project_url(@project)

    assert_response :success
    assert_match "Ver optimización pendiente", response.body
  end

  test "show hides the optimize button once the project has an optimization_id" do
    optimization = Optimization.create!(status: "confirmada")
    @project.update_columns(optimization_id: optimization.id)

    get project_url(@project)

    assert_response :success
    assert_no_match "Optimizar Corte", response.body
    # The optimization is already confirmed, so the pending-review link must not show either.
    assert_no_match "Ver optimización pendiente", response.body
  end

  test "show renders the optimize button when the project has no optimization" do
    get project_url(@project)

    assert_response :success
    assert_match "Optimizar Corte", response.body
  end

  test "show keeps the Editar link once the optimization is confirmed, but still hides Optimizar Corte" do
    optimization = Optimization.create!(status: "confirmada")
    @project.update_columns(optimization_id: optimization.id, status: Project::COMPLETED, date_of_optimization: Date.current)

    get project_url(@project)
    assert_response :success
    assert_match "Editar", response.body
    assert_no_match "Optimizar Corte", response.body

    get new_project_url(project_id: @project.id)
    assert_response :success
  end

  # --- end to end ---

  test "end to end: optimize, cancel, optimize again, confirm" do
    plate = build_glassplate(quantity: 10)

    first_payload = optimizer_payload(deleted_stock: [ plate.id ] * 4)
    with_stubbed_optimizer(first_payload) { post optimize_project_url(@project) }

    @project.reload
    assert_equal Project::AWAITING_ACCEPTANCE, @project.status
    first_optimization_id = @project.optimization_id
    assert_not_nil first_optimization_id

    post cancel_optimize_project_url(@project)
    @project.reload
    assert_equal Project::PENDING, @project.status
    assert_nil @project.optimization_id
    assert_equal "cancelada", Optimization.find(first_optimization_id).status
    assert_equal 10, plate.reload.quantity

    second_payload = optimizer_payload(deleted_stock: [ plate.id ] * 6)
    with_stubbed_optimizer(second_payload) { post optimize_project_url(@project) }

    @project.reload
    second_optimization_id = @project.optimization_id
    assert_not_nil second_optimization_id
    assert_not_equal first_optimization_id, second_optimization_id

    post accept_optimize_project_url(@project)

    @project.reload
    assert_equal Project::COMPLETED, @project.status
    assert_equal 4, plate.reload.quantity
    assert_equal "confirmada", Optimization.find(second_optimization_id).status
  end

  # --- update: stage 4 optimization protection ---

  test "update without confirmation blocks a glass edit on a project with a pending optimization" do
    setup = setup_pending_optimization
    other = build_project(name: "Obra Hermana", optimization_id: setup[:optimization].id, status: Project::AWAITING_ACCEPTANCE)
    cut = build_glasscutting(@project)

    patch project_url(@project), params: {
      project: {
        name: @project.name,
        phone: @project.phone,
        glasscuttings_attributes: { "0" => { id: cut.id, width: 999 } }
      }
    }

    assert_redirected_to new_project_path(project_id: @project.id)
    assert_match "Obra Hermana", flash[:alert]
    assert_match "se va a cancelar", flash[:alert]

    assert_equal 500, cut.reload.width
    assert_equal "pendiente", setup[:optimization].reload.status
    @project.reload
    other.reload
    assert_equal setup[:optimization].id, @project.optimization_id
    assert_equal setup[:optimization].id, other.optimization_id
  end

  test "update with only a dvh innertube change on a pending project does not cancel the optimization" do
    setup = setup_pending_optimization
    dvh = build_dvh(@project)

    patch project_url(@project), params: {
      project: {
        name: @project.name,
        phone: @project.phone,
        dvhs_attributes: { "0" => { id: dvh.id, innertube: 9 } }
      }
    }

    assert_redirected_to projects_path
    assert_equal 9, dvh.reload.innertube
    assert_equal "pendiente", setup[:optimization].reload.status
    @project.reload
    assert_equal setup[:optimization].id, @project.optimization_id
  end

  test "update with only a dvh innertube change is allowed on a confirmed project" do
    optimization = Optimization.create!(status: "confirmada")
    @project.update_columns(optimization_id: optimization.id, status: Project::COMPLETED)
    dvh = build_dvh(@project)

    patch project_url(@project), params: {
      project: {
        name: @project.name,
        phone: @project.phone,
        dvhs_attributes: { "0" => { id: dvh.id, innertube: 9 } }
      }
    }

    assert_redirected_to projects_path
    assert_equal 9, dvh.reload.innertube
  end

  test "update with confirmation cancels the optimization for the whole group and saves the glass edit" do
    setup = setup_pending_optimization
    other = build_project(name: "Obra Hermana", optimization_id: setup[:optimization].id, status: Project::AWAITING_ACCEPTANCE)
    cut = build_glasscutting(@project)

    patch project_url(@project), params: {
      confirm_optimization_cancel: "1",
      project: {
        name: @project.name,
        phone: @project.phone,
        glasscuttings_attributes: { "0" => { id: cut.id, width: 999 } }
      }
    }

    assert_redirected_to projects_path

    assert_equal 999, cut.reload.width
    assert_equal "cancelada", setup[:optimization].reload.status

    @project.reload
    other.reload
    assert_nil @project.optimization_id
    assert_equal Project::PENDING, @project.status
    assert_nil other.optimization_id
    assert_equal Project::PENDING, other.status

    assert_not Scrap.exists?(setup[:new_scrap].id)
    assert_nil setup[:consumed_scrap].reload.optimization_dst_id
    assert_equal 0, OptimizationPlateUsage.where(optimization_id: setup[:optimization].id).count
  end

  test "update with confirmation rolls back the optimization cancellation when the save fails" do
    setup = setup_pending_optimization
    cut = build_glasscutting(@project)

    patch project_url(@project), params: {
      confirm_optimization_cancel: "1",
      project: {
        name: "",
        phone: @project.phone,
        glasscuttings_attributes: { "0" => { id: cut.id, width: 999 } }
      }
    }

    assert_redirected_to new_project_path(project_id: @project.id)

    assert_equal 500, cut.reload.width
    assert_equal "pendiente", setup[:optimization].reload.status
    @project.reload
    assert_equal setup[:optimization].id, @project.optimization_id
    assert_equal Project::AWAITING_ACCEPTANCE, @project.status
    assert Scrap.exists?(setup[:new_scrap].id)
    assert_equal setup[:optimization].id, setup[:consumed_scrap].reload.optimization_dst_id
  end

  test "update with a non-glass edit on a pending project does not cancel the optimization" do
    setup = setup_pending_optimization
    build_glasscutting(@project)

    patch project_url(@project), params: {
      project: { name: "Nuevo nombre", phone: @project.phone }
    }

    assert_redirected_to projects_path
    @project.reload
    assert_equal "Nuevo nombre", @project.name
    assert_equal setup[:optimization].id, @project.optimization_id
    assert_equal "pendiente", setup[:optimization].reload.status
  end

  test "update rejects a glass edit on a project with a confirmed optimization" do
    optimization = Optimization.create!(status: "confirmada")
    @project.update_columns(optimization_id: optimization.id, status: Project::COMPLETED)
    cut = build_glasscutting(@project)

    patch project_url(@project), params: {
      project: {
        name: @project.name,
        phone: @project.phone,
        glasscuttings_attributes: { "0" => { id: cut.id, width: 999 } }
      }
    }

    assert_redirected_to new_project_path(project_id: @project.id)
    assert_match "optimización confirmada", flash[:alert]
    assert_equal 500, cut.reload.width
  end

  test "update still allows editing non-glass fields and status on a project with a confirmed optimization" do
    optimization = Optimization.create!(status: "confirmada")
    @project.update_columns(optimization_id: optimization.id, status: Project::COMPLETED)

    patch project_url(@project), params: {
      project: { name: "Nombre actualizado", phone: @project.phone, status: Project::IN_PROGRESS }
    }

    assert_redirected_to projects_path
    @project.reload
    assert_equal "Nombre actualizado", @project.name
    assert_equal Project::IN_PROGRESS, @project.status
    assert_equal optimization.id, @project.optimization_id
  end

  test "update rejects manually setting status to Pendiente de aceptación" do
    patch project_url(@project), params: {
      project: { name: @project.name, phone: @project.phone, status: Project::AWAITING_ACCEPTANCE }
    }

    assert_redirected_to new_project_path(project_id: @project.id)
    assert_match "asigna el sistema", flash[:alert]
    @project.reload
    assert_equal Project::PENDING, @project.status
  end

  test "update rejects changing status on a project with a pending optimization" do
    optimization = Optimization.create!(status: "pendiente")
    @project.update_columns(optimization_id: optimization.id, status: Project::AWAITING_ACCEPTANCE)

    patch project_url(@project), params: {
      project: { name: @project.name, phone: @project.phone, status: Project::IN_PROGRESS }
    }

    assert_redirected_to new_project_path(project_id: @project.id)
    assert_match "optimización pendiente", flash[:alert]
    @project.reload
    assert_equal Project::AWAITING_ACCEPTANCE, @project.status
  end

  # --- destroy: stage 4 optimization protection ---

  test "destroy without confirmation blocks deleting a project with a pending optimization" do
    setup = setup_pending_optimization
    other = build_project(name: "Obra Hermana", optimization_id: setup[:optimization].id, status: Project::AWAITING_ACCEPTANCE)

    assert_no_difference("Project.count") do
      delete project_url(@project)
    end

    assert_redirected_to project_path(@project)
    assert_match "Obra Hermana", flash[:alert]
    assert_equal "pendiente", setup[:optimization].reload.status
    assert_equal setup[:optimization].id, other.reload.optimization_id
  end

  test "destroy with confirmation cancels the optimization for the whole group and deletes the project" do
    setup = setup_pending_optimization
    other = build_project(name: "Obra Hermana", optimization_id: setup[:optimization].id, status: Project::AWAITING_ACCEPTANCE)

    assert_difference("Project.count", -1) do
      delete project_url(@project), params: { confirm_optimization_cancel: "1" }
    end

    assert_redirected_to projects_path
    assert_equal "cancelada", setup[:optimization].reload.status
    other.reload
    assert_nil other.optimization_id
    assert_equal Project::PENDING, other.status
    assert_not Project.exists?(@project.id)
    assert_not Scrap.exists?(setup[:new_scrap].id)
    assert_nil setup[:consumed_scrap].reload.optimization_dst_id
  end

  test "show renders the delete warning as the turbo_confirm when the optimization is pending" do
    setup = setup_pending_optimization

    get project_url(@project)

    assert_response :success
    assert_match @project.pending_optimization_delete_warning, response.body
  end

  test "destroy is allowed without touching stock when the optimization is confirmed" do
    optimization = Optimization.create!(status: "confirmada")
    @project.update_columns(optimization_id: optimization.id, status: Project::COMPLETED)
    plate = build_glassplate(quantity: 10)
    OptimizationPlateUsage.create!(optimization: optimization, glassplate: plate, quantity: 3)

    assert_difference("Project.count", -1) do
      delete project_url(@project)
    end

    assert_redirected_to projects_path
    assert_equal 10, plate.reload.quantity
    assert_equal 1, OptimizationPlateUsage.where(optimization_id: optimization.id).count
  end
end
