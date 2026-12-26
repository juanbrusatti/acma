require 'test_helper'

# Covers the stage 5 stock-screen consistency changes to GlassplatesController#index:
# scraps are restricted to Scrap.existing (available + reserved, never
# pending creation), reserved scraps get a "Reservado" badge, and glassplate
# rows show their reserved quantity (via a grouped query, not per-row N+1).
class GlassplatesControllerTest < ActionDispatch::IntegrationTest
  def build_scrap(attrs = {})
    Scrap.create!({
      ref_number: rand(1..100_000),
      input_work: "OBRA TEST", scrap_type: "LAM", thickness: "5+5", color: "STB",
      width: 100, height: 100
    }.merge(attrs))
  end

  def build_glassplate(attrs = {})
    Glassplate.create!({
      glass_type: "LAM", thickness: "3+3", color: "INC", width: 500, height: 500, quantity: 10
    }.merge(attrs))
  end

  test "lists available and reserved scraps, excluding ones pending creation" do
    optimization = Optimization.create!(status: "pendiente")

    available = build_scrap
    reserved = build_scrap(optimization_dst_id: optimization.id)
    pending_creation = Scrap.create!(
      input_work: "OBRA TEST", scrap_type: "LAM", thickness: "5+5", color: "STB",
      width: 100, height: 100, optimization_src_id: optimization.id
    )

    get glassplates_url
    assert_response :success

    assert_select "tr[data-scrap-id='#{available.id}']"
    assert_select "tr[data-scrap-id='#{reserved.id}']"
    assert_select "tr[data-scrap-id='#{pending_creation.id}']", count: 0
  end

  test "shows a Reservado badge only on scraps reserved by a pending optimization" do
    optimization = Optimization.create!(status: "pendiente")

    available = build_scrap
    reserved = build_scrap(optimization_dst_id: optimization.id)

    get glassplates_url
    assert_response :success

    assert_select "tr[data-scrap-id='#{reserved.id}']" do
      assert_select "span", text: "Reservado"
    end
    assert_select "tr[data-scrap-id='#{available.id}']" do
      assert_select "span", text: "Reservado", count: 0
    end
  end

  test "shows reserved quantity next to a glassplate's quantity without changing the displayed quantity" do
    plate_with_reservation = build_glassplate(quantity: 10)
    plate_without_reservation = build_glassplate(quantity: 6)

    optimization = Optimization.create!(status: "pendiente")
    OptimizationPlateUsage.create!(optimization: optimization, glassplate: plate_with_reservation, quantity: 4)

    get glassplates_url
    assert_response :success

    assert_select "tr[data-glassplate-id='#{plate_with_reservation.id}']" do
      assert_select "span.text-lg", text: "10"
      assert_select "span", text: "4 reservadas"
    end
    assert_select "tr[data-glassplate-id='#{plate_without_reservation.id}']" do
      assert_select "span.text-lg", text: "6"
      assert_select "span", text: /reservadas/, count: 0
    end
  end

  test "reserved quantity only counts usages from pending optimizations, not confirmed or cancelled ones" do
    plate = build_glassplate(quantity: 10)

    confirmed = Optimization.create!(status: "confirmada")
    cancelled = Optimization.create!(status: "cancelada")
    OptimizationPlateUsage.create!(optimization: confirmed, glassplate: plate, quantity: 3)
    OptimizationPlateUsage.create!(optimization: cancelled, glassplate: plate, quantity: 2)

    get glassplates_url
    assert_response :success

    assert_select "tr[data-glassplate-id='#{plate.id}']" do
      assert_select "span", text: /reservadas/, count: 0
    end
  end
end
