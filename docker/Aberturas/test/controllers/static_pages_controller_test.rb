require 'test_helper'

# Covers the stage 5 dashboard reminder cards wired into StaticPagesController#home
# ("N obras esperando confirmación" / "N obras sin optimizar") and the stock
# card's scrap count now using Scrap.existing (see .kb/decisions under
# optimization-pending-system-design.md).
class StaticPagesControllerTest < ActionDispatch::IntegrationTest
  def build_scrap(attrs = {})
    Scrap.create!({
      ref_number: rand(1..100_000),
      input_work: "OBRA TEST", scrap_type: "LAM", thickness: "5+5", color: "STB",
      width: 100, height: 100
    }.merge(attrs))
  end

  test "home renders neutral empty state for both reminder cards when there is nothing pending" do
    Project.destroy_all

    get root_url
    assert_response :success

    assert_match "Sin obras pendientes", response.body
    assert_match "Todas las obras están optimizadas", response.body
    # Neutral state: no link to an index filtered for a known-empty list.
    assert_select "a[href=?]", projects_path(status: Project::AWAITING_ACCEPTANCE), count: 0
    assert_select "a[href=?]", projects_path(optimization: "none"), count: 0
  end

  test "home counts awaiting-acceptance and without-optimization projects correctly across a mix of states" do
    Project.destroy_all

    pending_optimization = Optimization.create!(status: "pendiente")
    confirmed_optimization = Optimization.create!(status: "confirmada")

    awaiting_one = Project.create!(name: "Obra awaiting 1", phone: "1", status: Project::AWAITING_ACCEPTANCE, optimization_id: pending_optimization.id)
    awaiting_two = Project.create!(name: "Obra awaiting 2", phone: "2", status: Project::AWAITING_ACCEPTANCE, optimization_id: Optimization.create!(status: "pendiente").id)

    unoptimized = Project.create!(name: "Obra sin optimizar", phone: "3", status: Project::PENDING)
    # A cancelled optimization reverts the project to Pendiente and clears
    # optimization_id - it must show up again as "sin optimizar".
    cancelled = Project.create!(name: "Obra cancelada", phone: "4", status: Project::PENDING, optimization_id: nil)

    # Terminado with no optimization is NOT a "sin optimizar" reminder.
    Project.create!(name: "Obra terminada sin optimizar", phone: "5", status: Project::COMPLETED)
    # Already optimized (confirmed) and finished - not counted anywhere.
    Project.create!(name: "Obra confirmada", phone: "6", status: Project::COMPLETED, optimization_id: confirmed_optimization.id)
    # In progress but already has an optimization pending - not "sin optimizar".
    Project.create!(name: "Obra en proceso optimizada", phone: "7", status: Project::IN_PROGRESS, optimization_id: Optimization.create!(status: "pendiente").id)

    get root_url
    assert_response :success

    assert_equal 2, Project.awaiting_acceptance.count
    assert_equal 2, Project.without_optimization.count

    assert_match "2 obras esperando confirmación", response.body
    assert_match "2 obras sin optimizar", response.body

    assert_select "a[href=?]", projects_path(status: Project::AWAITING_ACCEPTANCE)
    assert_select "a[href=?]", projects_path(optimization: "none")
  end

  test "home stock card scrap count excludes pending-creation scraps and includes reserved ones" do
    optimization = Optimization.create!(status: "pendiente")

    available = build_scrap
    reserved = build_scrap(optimization_dst_id: optimization.id)
    pending_creation = Scrap.create!(
      input_work: "OBRA TEST", scrap_type: "LAM", thickness: "5+5", color: "STB",
      width: 100, height: 100, optimization_src_id: optimization.id
    )

    expected_total = Scrap.existing.count
    assert_includes Scrap.existing, available
    assert_includes Scrap.existing, reserved
    assert_not_includes Scrap.existing, pending_creation

    get root_url
    assert_response :success
    assert_match "#{expected_total} Retazos", response.body
  end
end
