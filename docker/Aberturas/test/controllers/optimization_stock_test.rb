require "test_helper"

# Accepting an optimization must discount only the plates the optimizer actually
# used, never the whole row's quantity
class OptimizationStockTest < ActionDispatch::IntegrationTest
  setup do
    @project = projects(:one)
    @json_path = Rails.root.join("tmp", "optimizations", "project_#{@project.id}_summary.json")
    FileUtils.mkdir_p(@json_path.dirname)
    @row = Glassplate.create!(glass_type: "FLO", thickness: "5mm", color: "INC", width: 3600, height: 2500, quantity: 10)
  end

  teardown { FileUtils.rm_f(@json_path) }

  def accept_with(deleted_stock)
    File.write(@json_path, JSON.generate("new_scraps" => {}, "deleted_scrap" => [], "deleted_stock" => deleted_stock))
    post accept_optimize_project_url(@project)
    assert_redirected_to projects_path
  end

  test "using one plate of a row of ten leaves nine" do
    accept_with([ @row.id.to_s ])

    assert_equal 9, @row.reload.quantity
  end

  test "each repeated id is one more plate used" do
    accept_with([ @row.id.to_s, @row.id.to_s ])

    assert_equal 8, @row.reload.quantity
  end

  test "using every plate of the row leaves it at zero but does not destroy it" do
    accept_with([ @row.id.to_s ] * 10)

    assert Glassplate.exists?(@row.id)
    assert_equal 0, @row.reload.quantity
  end

  test "using more plates than the row has floors quantity at zero" do
    accept_with([ @row.id.to_s ] * 15)

    assert Glassplate.exists?(@row.id)
    assert_equal 0, @row.reload.quantity
  end

  test "only the rows that were used change" do
    other = glassplates(:laminated_glass)

    accept_with([ @row.id.to_s ])

    assert_equal 2, other.reload.quantity
  end

  test "ids that no longer exist are ignored" do
    accept_with([ "999999", @row.id.to_s ])

    assert_equal 9, @row.reload.quantity
  end
end
